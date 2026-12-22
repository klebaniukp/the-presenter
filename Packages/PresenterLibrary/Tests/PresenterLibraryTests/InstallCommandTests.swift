import Foundation
import os
import Testing
@testable import PresenterLibrary
@testable import ShowSetup

// No test here reaches the network or a font folder of the Mac: `FakeDownloader` stands in for every download, and
// all folders lie in one temporary folder. The fonts are made at test time: a copy of a system font with a name
// table of its own, which is never committed.

private final class Log: Sendable {
    private let state = OSAllocatedUnfairLock<[String]>(initialState: [])
    var entries: [String] { state.withLock { $0 } }
    func add(_ entry: String) { state.withLock { $0.append(entry) } }
    func clear() { state.withLock { $0 = [] } }
}

/// What the fake answers. Nil fields: the address that was asked, status 200.
private struct FakeAnswer: Sendable {
    var content = Data()
    var finalURL: String?
    var status = 200
    var failure: DownloadFailure?
    var before: @Sendable () -> Void = {}
}

private struct FakeDownloader: Downloading {
    let answer: FakeAnswer
    let asked: Log

    func download(_ url: URL, to file: URL) async throws(DownloadFailure) -> Downloaded {
        asked.add(url.absoluteString)
        answer.before()
        if let failure = answer.failure { throw failure }
        do { try answer.content.write(to: file) } catch { throw .notWritable }
        return Downloaded(url: answer.finalURL.flatMap(URL.init(string:)) ?? url, status: answer.status)
    }
}

private let maker = TestFontFile.Name.windows(8, "Microsoft Corp.")
private let carried = TestFontFile.Name.windows(13, "Font licence line one\nline two")

private func aptos(_ family: String = "Aptos", _ style: String = "Regular", postScript: String? = nil,
                   others: [TestFontFile.Name] = [maker, carried]) throws -> Data {
    try TestFontFile.data(family: family, style: style, postScript: postScript, others: others)
}

private func package(_ entries: [(String, Data)]) -> Data { TestZip(entries.map { TestZip.Entry($0.0, $0.1) }).data }

/// Two fonts, a licence and things that are never installed.
private func usualEntries() throws -> [(String, Data)] {
    [("Microsoft Aptos Fonts/Aptos.ttf", try aptos()),
     ("Microsoft Aptos Fonts/Aptos-Display-Bold.TTF", try aptos("Aptos Display", "Bold")),
     ("Microsoft Aptos Fonts/LICENSE.txt", Data("Terms of the package\r\nSecond\tline\u{1B}[2J\r\n".utf8)),
     ("Microsoft Aptos Fonts/setup.command", Data("#!/bin/sh\nexit 1\n".utf8)),
     ("Microsoft Aptos Fonts/run.exe", Data([0x4D, 0x5A])),
     ("__MACOSX/Microsoft Aptos Fonts/._Aptos.ttf", Data("resource fork".utf8)),
     ("Microsoft Aptos Fonts/.hidden.ttf", Data("hidden".utf8)), ("Microsoft Aptos Fonts/", Data())]
}

private let fontNames = ["Aptos-Display-Bold.TTF", "Aptos.ttf"]

private final class InstallPlace {
    let folder: URL
    let user: URL // not there until `install` or a test makes it
    let computer: URL
    let office: URL // stands in for PowerPoint's fonts
    let temporary: URL
    let printed = Log()
    let asked = Log()
    let prompts = Log()

    var answer = FakeAnswer()
    var reply: String? = "yes"
    var userID: (real: uid_t, effective: uid_t) = (501, 501)
    var minimumBytes = 0
    var interruption = Interruption()
    var whenPrinted: @Sendable (String, Interruption) -> Void = { _, _ in }
    var whenAsked: @Sendable (Interruption) -> Void = { _ in }

    init(_ entries: [(String, Data)]? = nil) throws {
        folder = try temporaryFolder()
        user = folder.appendingPathComponent("home/Library/Fonts", isDirectory: true)
        computer = folder.appendingPathComponent("computer", isDirectory: true)
        office = folder.appendingPathComponent("office", isDirectory: true)
        temporary = folder.appendingPathComponent("tmp", isDirectory: true)
        for made in [computer, office, temporary] {
            try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false)
        }
        answer.content = package(try entries ?? usualEntries())
    }

    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: user.path)
        try? FileManager.default.removeItem(at: folder)
    }

    var lines: [String] { printed.entries }

    func run(_ arguments: [String] = []) async -> Int32 {
        printed.clear()
        return await runPresenterFonts(["install"] + arguments, context())
    }

    func context() -> SetupContext {
        let (user, computer, office) = (user, computer, office)
        let (interruption, whenPrinted, whenAsked) = (interruption, whenPrinted, whenAsked)
        var context = SetupContext(
            executableDirectory: nil,
            makeCatalogue: {
                FontCatalogue(folders: [user, computer, office], userFonts: user, readsInstalled: false)
            },
            print: { [printed] line in
                printed.add(line)
                whenPrinted(line, interruption)
            })
        let (reply, userID) = (reply, userID)
        context.install = InstallContext(
            userFontsDirectory: user, computerFontsDirectory: computer, temporaryDirectory: temporary,
            downloader: FakeDownloader(answer: answer, asked: asked),
            confirm: { [prompts] in
                prompts.add("asked")
                whenAsked(interruption)
                return reply
            },
            userID: { userID }, minimumArchiveBytes: minimumBytes, interruption: interruption)
        return context
    }

    /// The names in the user's font folder, hidden ones too; nil if it is not there.
    func installed() -> [String]? {
        (try? FileManager.default.contentsOfDirectory(atPath: user.path))?.sorted()
    }

    func content(_ name: String) throws -> Data { try Data(contentsOf: user.appendingPathComponent(name)) }

    func put(_ data: Data, at name: String, in folder: URL? = nil) throws {
        let file = (folder ?? user).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    /// Everything below the temporary folder of the test, to see that nothing was written elsewhere.
    func everything() -> [String] {
        (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).sorted()
    }

    var isClean: Bool { (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) == [] }

    /// Nothing installed, not even the folder, and nothing left over.
    func expectNothingInstalled(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(installed() == nil, sourceLocation: sourceLocation)
        #expect(everything() == ["computer", "office", "tmp"], sourceLocation: sourceLocation)
        #expect(!lines.contains { $0.hasPrefix("installed") }, sourceLocation: sourceLocation)
    }
}

private func permissions(_ file: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    return try #require(attributes[.posixPermissions] as? Int)
}

// MARK: - What it does

@Test func installAsksThenPutsTheFontsInTheUsersFolder() async throws {
    let entries = try usualEntries()
    let place = try InstallPlace(entries)
    #expect(await place.run() == 0)
    #expect(place.installed() == fontNames)
    #expect(try place.content("Aptos.ttf") == entries[0].1)
    #expect(try place.content("Aptos-Display-Bold.TTF") == entries[1].1)
    #expect(try permissions(place.user) == 0o700)
    #expect(try permissions(place.user.appendingPathComponent("Aptos.ttf")) == 0o644)
    #expect(place.isClean)
    #expect(place.asked.entries == [AptosPackage.address])
    #expect(place.prompts.entries.count == 1)

    let digestLine = try #require(place.lines.first { $0.hasPrefix("package: ") })
    #expect(digestLine.hasPrefix("package: \(place.answer.content.count) bytes, SHA-256 "))
    #expect(digestLine.split(separator: " ").last?.count == 64)
    let expected = [
        "  font     Aptos.ttf", "  font     Aptos-Display-Bold.TTF", "  ignored  LICENSE.txt",
        "  ignored  setup.command", "  ignored  run.exe", "Licence file LICENSE.txt:", "  | Terms of the package",
        "  | Second    line[2J", "Licence as written in the font files:", "  | Font licence line one", "  | line two",
        "Install these fonts for this user? Type yes:", "installed          Aptos.ttf",
        "installed          Aptos-Display-Bold.TTF",
    ]
    for line in expected { #expect(place.lines.contains(line), "\(line)") }
    // The licence of the two fonts is the same one, shown once, and it comes before the question.
    #expect(place.lines.filter { $0 == "  | line two" }.count == 1)
    let question = try #require(place.lines.firstIndex(of: "Install these fonts for this user? Type yes:"))
    let licence = try #require(place.lines.firstIndex(of: "  | Terms of the package"))
    #expect(licence < question)
    #expect(place.lines.last?.hasPrefix("Quit and reopen PowerPoint, Keynote and The Presenter") == true)
    #expect(!place.lines.joined().contains(place.folder.path))
}

@Test(arguments: ["no", "", "y", "YES", "yes please", nil] as [String?])
func installDoesNothingWithoutAYes(_ reply: String?) async throws {
    let place = try InstallPlace()
    place.reply = reply
    #expect(await place.run() == 3)
    place.expectNothingInstalled()
    #expect(place.lines.last?.hasPrefix("error: the licence was not accepted") == true)
}

@Test func installDoesNotAskWhenTheLicenceIsAccepted() async throws {
    let place = try InstallPlace()
    place.reply = nil
    #expect(await place.run(["--accept-license"]) == 0)
    #expect(place.prompts.entries.isEmpty)
    #expect(place.installed() == fontNames)
    #expect(place.lines.contains("  | Terms of the package"))
}

@Test(arguments: [(0, 0), (0, 501), (501, 0)] as [(uid_t, uid_t)])
func installRefusesToRunAsRoot(_ real: uid_t, _ effective: uid_t) async throws {
    let place = try InstallPlace()
    place.userID = (real, effective)
    for arguments in [[], ["--accept-license"], ["--unknown"]] {
        #expect(await place.run(arguments) == 2)
        #expect(place.lines.first?.hasPrefix("error: do not run install as root") == true)
        place.expectNothingInstalled()
    }
    #expect(place.asked.entries.isEmpty)
}

@Test(arguments: [["--help"], ["--unknown"], ["stray"], ["--archive"], ["--archive", "--force"], ["--accept-licence"]])
func installRefusesWrongArguments(_ arguments: [String]) async throws {
    let place = try InstallPlace()
    #expect(await place.run(arguments) == 2)
    #expect(place.lines.last == InstallOptions.usage)
    #expect(place.asked.entries.isEmpty)
    place.expectNothingInstalled()
}

private func allRequired() throws -> [(String, Data)] {
    try ["Aptos", "Aptos Display", "Aptos Narrow"].flatMap { family in
        try ["Regular", "Bold", "Italic", "Bold Italic"].map { style in
            ("\(family) \(style).ttf", try aptos(family, style))
        }
    }
}

@Test func aSecondInstallNeedsNoNetwork() async throws {
    let place = try InstallPlace(try allRequired())
    #expect(await place.run() == 0)
    #expect(place.installed()?.count == 12)

    #expect(await place.run() == 0)
    #expect(place.asked.entries.count == 1)
    #expect(place.lines.count == 1)
    #expect(place.lines.first?.contains("already installed") == true)

    #expect(await place.run(["--force"]) == 0)
    #expect(place.asked.entries.count == 2)
    #expect(place.lines.filter { $0.hasPrefix("already installed") }.count == 12)

    // One face less, and it is fetched again: the missing one is added.
    try FileManager.default.removeItem(at: place.user.appendingPathComponent("Aptos Narrow Bold Italic.ttf"))
    #expect(await place.run() == 0)
    #expect(place.asked.entries.count == 3)
    #expect(place.installed()?.count == 12)
    #expect(place.lines.filter { $0.hasPrefix("installed") }.count == 1)
}

@Test func powerPointsOwnCopyDoesNotCountAsInstalled() async throws {
    let place = try InstallPlace()
    for (name, data) in try allRequired() { try place.put(data, at: name, in: place.office) }
    #expect(await place.run() == 0)
    #expect(place.asked.entries.count == 1)
    #expect(place.installed() == fontNames)
}

// MARK: - What is already at the destination

@Test func anIdenticalFileStaysAndADifferentOneIsKeptUnlessReplaced() async throws {
    let entries = try usualEntries()
    let place = try InstallPlace(entries)
    try place.put(entries[0].1, at: "Aptos.ttf")
    let older = Data("an older font".utf8)
    try place.put(older, at: "Aptos-Display-Bold.TTF")

    #expect(await place.run() == 1)
    #expect(place.lines.contains("already installed  Aptos.ttf"))
    #expect(place.lines.contains { $0.hasPrefix("kept, differs      Aptos-Display-Bold.TTF") })
    #expect(try place.content("Aptos-Display-Bold.TTF") == older)
    #expect(place.installed() == fontNames)

    #expect(await place.run(["--replace"]) == 0)
    #expect(place.lines.contains("replaced           Aptos-Display-Bold.TTF"))
    #expect(try place.content("Aptos-Display-Bold.TTF") == entries[1].1)
    #expect(place.installed() == fontNames)
    #expect(place.isClean)
}

/// The same length with other bytes is another file.
@Test func aFileOfTheSameSizeWithOtherBytesDiffers() async throws {
    let entries = try usualEntries()
    let place = try InstallPlace(entries)
    var other = entries[0].1
    other[other.count - 1] ^= 1
    try place.put(other, at: "Aptos.ttf")
    #expect(await place.run() == 1)
    #expect(try place.content("Aptos.ttf") == other)
}

@Test func aFolderAtTheDestinationIsKept() async throws {
    let place = try InstallPlace()
    try place.put(Data("inside".utf8), at: "Aptos.ttf/inside.txt")
    for arguments in [[], ["--replace"]] {
        #expect(await place.run(arguments) == 1)
        #expect(place.lines.contains { $0.hasPrefix("kept               Aptos.ttf") })
        #expect(try place.content("Aptos.ttf/inside.txt") == Data("inside".utf8))
    }
    #expect(place.installed() == fontNames)
}

/// A link is never followed: not to compare, not to write. `--replace` replaces the link itself.
@Test(arguments: ["identical", "different", "dangling"])
func aLinkAtTheDestinationIsNotFollowed(_ kind: String) async throws {
    let entries = try usualEntries()
    let place = try InstallPlace(entries)
    let target = place.folder.appendingPathComponent("target")
    let before: Data? = kind == "identical" ? entries[0].1 : kind == "different" ? Data("other".utf8) : nil
    try before?.write(to: target)
    try FileManager.default.createDirectory(at: place.user, withIntermediateDirectories: true)
    let link = place.user.appendingPathComponent("Aptos.ttf")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    #expect(await place.run() == 1)
    #expect(place.lines.contains { $0.hasPrefix("kept, differs      Aptos.ttf") })
    #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == target.path)
    #expect((try? Data(contentsOf: target)) == before)

    #expect(await place.run(["--replace"]) == 0)
    #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil)
    #expect(try place.content("Aptos.ttf") == entries[0].1)
    #expect((try? Data(contentsOf: target)) == before)
}

@Test func aFontFolderThatIsAFileIsRefused() async throws {
    let place = try InstallPlace()
    try FileManager.default.createDirectory(at: place.user.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try Data("a file".utf8).write(to: place.user)
    #expect(await place.run() == 1)
    #expect(place.lines.last?.hasPrefix("error: the user's font folder cannot be used") == true)
    #expect(try Data(contentsOf: place.user) == Data("a file".utf8))
    #expect(place.isClean)
    #expect(!place.lines.joined().contains(place.folder.path))
}

@Test func aFontFolderThatIsALinkIsNotFollowed() async throws {
    let place = try InstallPlace()
    let elsewhere = place.folder.appendingPathComponent("elsewhere", isDirectory: true)
    for made in [elsewhere, place.user.deletingLastPathComponent()] {
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
    }
    try FileManager.default.createSymbolicLink(at: place.folder.appendingPathComponent("home/Library/Fonts"),
                                               withDestinationURL: elsewhere)
    #expect(await place.run() == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path) == [])
    #expect(place.isClean)
}

@Test func aFontThatCannotBeWrittenIsReportedAndLeavesNothing() async throws {
    let place = try InstallPlace()
    try FileManager.default.createDirectory(at: place.user, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place.user.path)
    #expect(await place.run() == 1)
    #expect(place.lines.contains("not written        Aptos.ttf"))
    #expect(place.lines.contains("not written        Aptos-Display-Bold.TTF"))
    #expect(place.installed() == [])
    #expect(place.isClean)
}

@Test(arguments: ["user", "computer"])
func aFontThatAnotherFileProvidesIsSkipped(_ whose: String) async throws {
    let place = try InstallPlace()
    // Another file, with the same PostScript name as the package's regular font.
    let other = try TestFontFile.data(family: "Some Face", style: "Light", postScript: "TestFace-Aptos-Regular")
    try place.put(other, at: "deeper/Old.ttf", in: whose == "user" ? place.user : place.computer)
    #expect(await place.run() == 0)
    #expect(place.lines.contains("skipped            Aptos.ttf  (already provided by Old.ttf)"))
    #expect(place.lines.contains("installed          Aptos-Display-Bold.TTF"))
    #expect(!FileManager.default.fileExists(atPath: place.user.appendingPathComponent("Aptos.ttf").path))
}

@Test func twoFontsOfThePackageWithOnePostScriptNameAreNotBothInstalled() async throws {
    let place = try InstallPlace([("A.ttf", try aptos(postScript: "One")),
                                  ("B.ttf", try aptos("Aptos", "Bold", postScript: "One"))])
    #expect(await place.run() == 0)
    #expect(place.installed() == ["A.ttf"])
    #expect(place.lines.contains("skipped            B.ttf  (already provided by A.ttf)"))
}

@Test func aCollectionIsInstalledWhenEveryFaceIsAptos() async throws {
    let collection = TestFontFile.collection([try aptos(), try aptos("Aptos Narrow", "Bold")])
    let place = try InstallPlace([("Aptos.ttc", collection)])
    #expect(await place.run() == 0)
    #expect(try place.content("Aptos.ttc") == collection)
    let catalogue = FontCatalogue(folders: [place.user], userFonts: place.user, readsInstalled: false)
    #expect(catalogue.sources(of: "Aptos Narrow") == [.user])
}

// MARK: - Packages that are refused

/// One good font goes first, so that a refusal shows that nothing at all is installed.
private func refused(_ name: String, _ data: Data, because reason: String,
                     sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let place = try InstallPlace([("Aptos.ttf", try aptos()), (name, data)])
    #expect(await place.run(["--accept-license"]) == 2, sourceLocation: sourceLocation)
    #expect(place.lines.last?.hasPrefix("error: the package is refused: ") == true, sourceLocation: sourceLocation)
    #expect(place.lines.last?.contains(reason) == true, "\(place.lines)", sourceLocation: sourceLocation)
    place.expectNothingInstalled(sourceLocation: sourceLocation)
}

@Test func aPackageWithAFontThatIsNotMicrosoftsAptosIsRefused() async throws {
    for family in ["Arial", "Aptosine", "aptos", "Not Aptos"] {
        try await refused("b.ttf", try aptos(family), because: "is not of the Aptos family")
    }
    for others in [[TestFontFile.Name.windows(8, "Somebody Else")], [.windows(8, "Not Microsoft")], [carried]] {
        try await refused("b.ttf", try aptos(others: others), because: "does not say that Microsoft made it")
    }
}

@Test func aPackageWithAFileThatIsNoFontIsRefused() async throws {
    for data in [Data("#!/bin/sh\necho no\n".utf8), Data(), Data([0x4D, 0x5A, 0, 0]), try aptos().prefix(200)] {
        try await refused("b.ttf", data, because: "is not a font that macOS reads whole")
    }
}

@Test func everyFaceOfACollectionIsChecked() async throws {
    let other = TestFontFile.collection([try aptos(), try aptos("Arial")])
    try await refused("b.ttc", other, because: "is not of the Aptos family")
    let unsigned = TestFontFile.collection([try aptos(), try aptos("Aptos", "Bold", others: [])])
    try await refused("b.ttc", unsigned, because: "does not say that Microsoft made it")
    let short = TestFontFile.collection([try aptos(), try aptos("Aptos", "Bold")], count: 3)
    try await refused("b.ttc", short, because: "is not a font that macOS reads whole")
}

@Test func twoFontsWithOneNameAreRefused() async throws {
    try await refused("other/APTOS.TTF", try aptos("Aptos", "Bold"), because: "two fonts named APTOS.TTF")
}

@Test func aFontFileWithControlCharactersInItsNameIsRefused() async throws {
    for name in ["b\u{1B}[2J.ttf", "b\u{202E}.ttf", "b\n.ttf", String(repeating: "b", count: 201) + ".ttf"] {
        try await refused(name, try aptos("Aptos", "Bold"), because: "the name of a font file is unusable")
    }
}

@Test func anOversizedFontIsRefused() async throws {
    let large = Data(count: AptosPackage.fontBytes + 1)
    try await refused("b.ttf", large, because: "entryTooLarge")
}

private func refusedArchive(_ zip: Data, because reason: String,
                            sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let place = try InstallPlace()
    place.answer.content = zip
    #expect(await place.run(["--accept-license"]) == 2, sourceLocation: sourceLocation)
    #expect(place.lines.last?.contains(reason) == true, "\(place.lines)", sourceLocation: sourceLocation)
    place.expectNothingInstalled(sourceLocation: sourceLocation)
}

@Test func anArchiveThatLeavesItsFolderOrHoldsALinkIsRefused() async throws {
    let good = TestZip.Entry("Aptos.ttf", try aptos())
    for name in ["../evil.ttf", "a/../../evil.ttf", "/tmp/evil.ttf", "a\\..\\evil.ttf"] {
        try await refusedArchive(TestZip([good, .init(name, try aptos())]).data, because: "unsafeName")
    }
    var link = TestZip.Entry("link.ttf", Data("/etc/hosts".utf8), isDeflated: false)
    link.attributes = UInt32(S_IFLNK | 0o755) << 16
    try await refusedArchive(TestZip([good, link]).data, because: "(link)")
    var locked = TestZip.Entry("b.ttf", try aptos("Aptos", "Bold"))
    locked.flags |= 1
    try await refusedArchive(TestZip([good, locked]).data, because: "encrypted")
}

@Test func anArchiveWithTooMuchInItIsRefused() async throws {
    let good = TestZip.Entry("Aptos.ttf", try aptos())
    let many = [good] + (0..<200).map { TestZip.Entry("\($0).txt", Data()) }
    try await refusedArchive(TestZip(many).data, because: "tooManyEntries")
    var large = TestZip.Entry("large.bin", Data([0]))
    large.size = 100_000_001
    try await refusedArchive(TestZip([good, large]).data, because: "unpacksTooLarge")
}

@Test func anArchiveWithoutFontsOrNoArchiveIsRefused() async throws {
    try await refusedArchive(package([("LICENSE.txt", Data("terms".utf8))]), because: "it holds no font")
    try await refusedArchive(Data("<html>experiencing high demand</html>".utf8), because: "cannot be unpacked")
    let whole = package(try usualEntries())
    try await refusedArchive(whole.prefix(whole.count / 2), because: "cannot be unpacked")
}

// MARK: - The download

@Test(arguments: [
    "http://download.microsoft.com/a.zip", "https://example.com/a.zip",
    "https://download.microsoft.com.evil.test/a.zip", "https://evil.download.microsoft.com/a.zip",
])
func aDownloadThatEndsSomewhereElseIsRefused(_ address: String) async throws {
    let place = try InstallPlace()
    place.answer.finalURL = address
    #expect(await place.run(["--accept-license"]) == 2)
    #expect(place.lines.last?.contains("an address other than https://download.microsoft.com") == true)
    place.expectNothingInstalled()
}

@Test func aFailedDownloadSaysWhatToDo() async throws {
    let cases: [(DownloadFailure?, Int, String)] = [
        (.offline, 200, "offline: connect and run again"), (.timedOut, 200, "took too long"),
        (.refusedAddress, 200, "an address other than"), (.tooLarge, 200, "larger than the package"),
        (.failed(-1200), 200, "error -1200"), (nil, 404, "status 404"), (nil, 206, "status 206"),
    ]
    for (failure, status, expected) in cases {
        let place = try InstallPlace()
        place.answer.failure = failure
        place.answer.status = status
        #expect(await place.run(["--accept-license"]) == 2)
        let line = place.lines.last ?? ""
        #expect(line.contains(expected), "\(line)")
        #expect(line.contains(AptosPackage.page))
        #expect(line.contains("--archive"))
        #expect(!line.contains(place.folder.path))
        place.expectNothingInstalled()
    }
}

@Test func aDownloadThatIsTooSmallOrTooLargeIsRefused() async throws {
    let small = try InstallPlace([("LICENSE.txt", Data("terms".utf8))])
    small.minimumBytes = AptosPackage.minimumBytes
    #expect(await small.run(["--accept-license"]) == 2)
    #expect(small.lines.last?.contains("smaller than the package can be") == true)
    small.expectNothingInstalled()

    let large = try InstallPlace()
    large.answer.content = Data(count: AptosPackage.maximumBytes + 1)
    #expect(await large.run(["--accept-license"]) == 2)
    #expect(large.lines.last?.contains("larger than the package can be") == true)
    large.expectNothingInstalled()
}

@Test func theRealDownloadIsHeldToMicrosoftsAddressAndSize() throws {
    #expect(AptosPackage.address == "https://download.microsoft.com/download/8/6/0/"
        + "860a94fa-7feb-44ef-ac79-c072d9113d69/Microsoft%20Aptos%20Fonts.zip")
    #expect(AptosPackage.minimumBytes == 500_000)
    #expect(AptosPackage.maximumBytes == 30_000_000)
    let rules: [(String, Bool)] = [
        (AptosPackage.address, true), ("HTTPS://Download.Microsoft.COM/a", true),
        ("http://download.microsoft.com/a", false), ("ftp://download.microsoft.com/a", false),
        ("https://microsoft.com/a", false), ("https://download.microsoft.com.evil.test/a", false),
        ("https://evil.test/download.microsoft.com", false), ("https://download.microsoft.com./a", false),
        ("https://user@download.microsoft.com/a", false), ("https://:secret@download.microsoft.com/a", false),
        ("https://download.microsoft.com:443/a", false), ("https://download.microsoft.com:8443/a", false),
        ("https://download.microsoft.com@evil.test/a", false), ("file:///download.microsoft.com", false),
    ]
    for (address, isAllowed) in rules {
        #expect(DownloadRules.allows(try #require(URL(string: address))) == isAllowed, "\(address)")
    }
    #expect(!DownloadRules.isTooLarge(-1))
    #expect(!DownloadRules.isTooLarge(Int64(AptosPackage.maximumBytes)))
    #expect(DownloadRules.isTooLarge(Int64(AptosPackage.maximumBytes) + 1))
}

// MARK: - A file instead of the download

@Test func installTakesAFileInsteadOfTheDownload() async throws {
    let place = try InstallPlace()
    place.minimumBytes = AptosPackage.minimumBytes // of the download only
    let file = place.folder.appendingPathComponent("given.zip")
    try place.answer.content.write(to: file)
    let link = place.folder.appendingPathComponent("link.zip")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(await place.run(["--archive", link.path, "--accept-license"]) == 0)
    #expect(place.asked.entries.isEmpty)
    #expect(place.installed() == fontNames)
    #expect(try Data(contentsOf: file) == place.answer.content)
    #expect(place.isClean)
}

@Test func installRefusesAFileItCannotTake() async throws {
    let place = try InstallPlace()
    let large = place.folder.appendingPathComponent("large.zip")
    try Data(count: AptosPackage.maximumBytes + 1).write(to: large)
    let gone = place.folder.appendingPathComponent("gone.zip").path
    for (path, reason) in [(gone, "cannot read gone.zip"), (place.temporary.path, "cannot read tmp"),
                           ("/dev/null", "cannot read null"), (large.path, "larger than the package")] {
        #expect(await place.run(["--archive", path]) == 2)
        #expect(place.lines.last?.contains(reason) == true, "\(place.lines)")
        #expect(!place.lines.joined().contains(place.folder.path))
        #expect(place.installed() == nil)
        #expect(place.isClean)
    }
    #expect(place.asked.entries.isEmpty)
}

// MARK: - The licence

@Test func aLicenceThatCannotBeShownIsNamed() async throws {
    let place = try InstallPlace([
        ("Aptos.ttf", try aptos(others: [maker])), ("EULA.rtf", Data("{\\rtf1}".utf8)),
        ("terms of use.md", Data(count: AptosPackage.textBytes + 1)),
        ("Licence.txt", try #require("Wide text".data(using: .utf16))),
    ])
    #expect(await place.run() == 0)
    #expect(place.lines.contains("Licence file EULA.rtf is not shown: read it from the archive."))
    #expect(place.lines.contains("Licence file terms of use.md is not shown: read it from the archive."))
    #expect(place.lines.contains("  | Wide text"))
    #expect(place.lines.contains("The fonts carry no licence text."))
    #expect(place.installed() == ["Aptos.ttf"])
}

@Test func aPackageWithoutALicenceFileSaysSo() async throws {
    let place = try InstallPlace([("Aptos.ttf", try aptos())])
    #expect(await place.run() == 0)
    #expect(place.lines.contains("The package has no licence file."))
    #expect(place.lines.contains("  | Font licence line one"))
}

// MARK: - Interruption

@Test func anInterruptionDuringTheDownloadLeavesNothing() async throws {
    let place = try InstallPlace()
    let interruption = place.interruption
    place.answer.before = { interruption.interrupt() }
    #expect(await place.run(["--accept-license"]) == 130)
    place.expectNothingInstalled()
}

@Test func anInterruptionAtTheQuestionLeavesNothing() async throws {
    let place = try InstallPlace()
    place.whenAsked = { $0.interrupt() }
    #expect(await place.run() == 130)
    place.expectNothingInstalled()
}

@Test func anInterruptionBetweenTwoFontsLeavesWholeFilesOnly() async throws {
    let entries = try usualEntries()
    let place = try InstallPlace(entries)
    place.whenPrinted = { line, interruption in
        if line.hasPrefix("installed") { interruption.interrupt() }
    }
    #expect(await place.run() == 130)
    #expect(place.installed() == ["Aptos.ttf"])
    #expect(try place.content("Aptos.ttf") == entries[0].1)
    #expect(place.isClean)
    #expect(place.lines.last == "error: interrupted")
}

/// A signal of its own stands in for SIGINT, which would reach the whole test run.
@Test func aSignalRemovesTheTemporaryFolderAndStopsTheWork() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let held = folder.appendingPathComponent("held", isDirectory: true)
    let interruption = Interruption()
    #expect(interruption.makeFolder(held))
    #expect(try permissions(held) == 0o700)
    try Data("unpacked".utf8).write(to: held.appendingPathComponent("font.ttf"))

    let (stream, done) = AsyncStream.makeStream(of: Void.self)
    let sources = interruption.trap([SIGUSR2]) { done.yield() }
    defer { sources.forEach { $0.cancel() } }
    kill(getpid(), SIGUSR2)
    for await _ in stream { break }

    #expect(!FileManager.default.fileExists(atPath: held.path))
    #expect(interruption.holding { true } == nil)
    #expect(!interruption.makeFolder(held))
    #expect(!FileManager.default.fileExists(atPath: held.path))
}

// MARK: - Names that are told apart by their bytes

// To `String.split` a "/" followed by a combining mark is one `Character` and no "/". To the file system it is a "/".

/// The user's font folder holds "Sub", a link to a folder outside or a folder. Outside lies a file under each name that
/// a font of these tests could be taken to.
private func placeWithASubfolder(isLink: Bool, _ entries: [(String, Data)]) throws -> (InstallPlace, URL) {
    let place = try InstallPlace(entries)
    let outside = place.folder.appendingPathComponent("outside", isDirectory: true)
    let sub = place.user.appendingPathComponent("Sub")
    for made in [outside, place.user] {
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
    }
    if isLink {
        try FileManager.default.createSymbolicLink(at: sub, withDestinationURL: outside)
    } else {
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
    }
    for name in ["\u{301}x.ttf", "x.ttf"] { try Data("old".utf8).write(to: outside.appendingPathComponent(name)) }
    return (place, outside)
}

/// Every file and link below the temporary folder of the test, with what it holds.
private func tree(_ place: InstallPlace) -> [String: String] {
    var found: [String: String] = [:]
    for path in place.everything() {
        let file = place.folder.appendingPathComponent(path).path
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: file) {
            found[path] = "-> \(target)"
        } else {
            found[path] = FileManager.default.contents(atPath: file).map { "\($0.count) bytes \($0.hashValue)" } ?? "folder"
        }
    }
    return found
}

/// The three inputs of the review, and other marks that stick to the "/" before them.
@Test(arguments: [
    ("Sub/\u{301}x.ttf", true), ("Sub/\u{301}x.ttf", false), ("p/.\u{301}x.ttf", false), ("Sub/\u{300}x.ttf", true),
    ("Sub/\u{20DD}x.ttf", true), ("Sub/\u{FE0F}x.ttf", true), ("Sub/\u{200D}x.ttf", true), ("Sub/\u{93E}x.ttf", true),
    ("\u{301}x.ttf", false),
])
func aNameWithAMarkAfterASlashWritesNothingAnywhere(_ name: String, _ isLink: Bool) async throws {
    let (place, _) = try placeWithASubfolder(isLink: isLink, [(name, try aptos())])
    let before = tree(place)
    #expect(await place.run(["--replace", "--accept-license"]) == 2)
    #expect(tree(place) == before, "\(place.lines)")
    // The hidden one is ignored like every hidden file, so the package is left without a font.
    let expected = name.utf8.starts(with: "p/.".utf8) ? "it holds no font" : "the name of a font file is unusable"
    #expect(place.lines.last?.contains(expected) == true, "\(place.lines)")
}

/// A "prepend" character sticks to the "/" after it. A full-width or a division slash is no separator, to the file
/// system neither: it is a character of the name. None of these leaves the font folder.
@Test(arguments: [
    ("Sub\u{600}/x.ttf", "x.ttf"), ("Sub\u{2215}x.ttf", "Sub\u{2215}x.ttf"), ("Sub\u{FF0F}x.ttf", "Sub\u{FF0F}x.ttf"),
])
func aFontStaysInTheFontFolder(_ entry: String, _ installed: String) async throws {
    let data = try aptos()
    let (place, outside) = try placeWithASubfolder(isLink: true, [(entry, data)])
    #expect(await place.run(["--replace", "--accept-license"]) == 0)
    #expect(place.installed()?.map { Array($0.utf8) }.sorted { $0.lexicographicallyPrecedes($1) }
        == [Array("Sub".utf8), Array(installed.utf8)].sorted { $0.lexicographicallyPrecedes($1) })
    #expect(try place.content(installed) == data)
    for name in ["\u{301}x.ttf", "x.ttf"] {
        #expect(try Data(contentsOf: outside.appendingPathComponent(name)) == Data("old".utf8))
    }
}

/// The second guard: the step that writes takes only the name of a file in the folder, whatever unpacking gave it.
@Test(arguments: [
    "Sub/x.ttf", "Sub/\u{301}x.ttf", "Sub\u{600}/x.ttf", "../x.ttf", "..", ".", "", ".x.ttf", ".\u{301}x.ttf",
    "x.ttf\u{0}.txt",
])
func theInstallStepTakesOnlyAPlainName(_ name: String) throws {
    let (place, _) = try placeWithASubfolder(isLink: true, [("Aptos.ttf", try aptos())])
    let source = place.temporary.appendingPathComponent("font-0.ttf")
    try aptos().write(to: source)
    let before = tree(place)
    let context = place.context()
    let installer = Installer(context: context, machine: try #require(context.install))
    let font = AptosPackage.Font(name: name, file: source, postScriptNames: [], licences: [])
    #expect(try installer.install([font], replaces: true) == 1)
    #expect(tree(place) == before, "\(place.lines)")
    #expect(place.lines.contains { $0.hasPrefix("not written") }, "\(place.lines)")
}

/// What became of the fonts before is told truly.
@Test func anUnpackedFontThatCannotBeReadIsNotWrittenAndTheRestIsReported() async throws {
    let place = try InstallPlace()
    let temporary = place.temporary
    place.whenPrinted = { line, _ in
        guard line.hasPrefix("installed          Aptos.ttf") else { return }
        for folder in (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("font-1.ttf"))
        }
    }
    #expect(await place.run() == 1)
    #expect(place.installed() == ["Aptos.ttf"])
    #expect(place.lines.contains("not written        Aptos-Display-Bold.TTF"))
    #expect(!place.lines.joined().contains("Nothing was installed"))
    #expect(place.lines.last?.hasPrefix("Quit and reopen") == true)
    #expect(place.isClean)
}

@Test func aStrayArgumentOfInstallIsToldByItsLastNameAlsoWithAMark() async throws {
    let place = try InstallPlace()
    #expect(await place.run(["/secret/\u{301}stray"]) == 2)
    #expect(!place.lines.joined().contains("secret"), "\(place.lines)")
    #expect(await place.run(["--archive", "/secret/\u{301}gone.zip"]) == 2)
    #expect(!place.lines.joined().contains("secret"), "\(place.lines)")
}
