import Darwin
import Foundation
import PresenterCore
import Testing
@testable import PresenterSession

private let now = Date(timeIntervalSince1970: 1_800_000_000)

/// The number of the state in a readable file; -1 for anything else.
func loaded(_ file: URL) throws -> Int {
    number(of: try ShowSnapshot.decode(Data(contentsOf: file)).state)
}

private func load(_ file: URL) -> ShowLoadResult { ShowStateStore(fileURL: file).load(now: now) }

private func mode(of file: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
    return try #require(attributes[.posixPermissions] as? Int)
}

/// Replaces the first `old` in the file.
private func edit(_ file: URL, _ old: String, _ new: String) throws {
    var text = try String(contentsOf: file, encoding: .utf8)
    let range = try #require(text.range(of: old))
    text.replaceSubrange(range, with: new)
    try Data(text.utf8).write(to: file)
}

// MARK: - Writing

@Test func aMissingFolderIsMadeForTheOwnerOnly() throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("a/b/show.json", isDirectory: false)
    try ShowFile(url: file).write(numbered(1))
    #expect(try loaded(file) == 1)
    #expect(try mode(of: file) == 0o600)
    #expect(try mode(of: file.deletingLastPathComponent()) == 0o700)
}

@Test func theOldFileIsReplacedNotWrittenInto() throws {
    let folder = try TemporaryFolder()
    let file = ShowFile(url: folder.showFile)
    try file.write(numbered(1))
    let old = folder.url.appendingPathComponent("old", isDirectory: false)
    try FileManager.default.linkItem(at: folder.showFile, to: old) // a second name for the file as it is now
    try file.write(numbered(2))
    #expect(try loaded(old) == 1)
    #expect(try loaded(folder.showFile) == 2)
}

@Test func aWriteThatDiesBeforeTheRenameLeavesTheOldFile() throws {
    let folder = try TemporaryFolder(), crashed = try TemporaryFolder()
    let copy = crashed.url.appendingPathComponent("copy", isDirectory: true)
    try ShowFile(url: folder.showFile).write(numbered(1))
    let source = folder.url
    let file = ShowFile(url: folder.showFile, rename: { _, _ in
        // What the disk holds if the process ends here: the new file beside the old one.
        try? FileManager.default.copyItem(at: source, to: copy)
        errno = EIO
        return -1
    })
    #expect(throws: POSIXError.self) { try file.write(numbered(2)) }
    #expect(try loaded(folder.showFile) == 1)
    #expect(try folder.names() == ["show.json"]) // a failure that is survived leaves nothing behind

    let left = try FileManager.default.contentsOfDirectory(atPath: copy.path(percentEncoded: false))
    #expect(left.count == 2)
    guard case .restored(let restored) = load(copy.appendingPathComponent("show.json", isDirectory: false)) else {
        Issue.record("not restored after the crash")
        return
    }
    #expect(number(of: restored.state) == 1)
}

// MARK: - Loading what was written

@Test func noFileIsNothingSaved() throws {
    let folder = try TemporaryFolder()
    #expect(load(folder.showFile) == .nothingSaved)
    #expect(try folder.names() == [])
}

struct Damage: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let error: ShowSnapshotError
    let damage: @Sendable (URL) throws -> Void

    static let all = [
        Damage(testDescription: "truncated", error: .corrupt) { file in
            let data = try Data(contentsOf: file)
            try data.prefix(data.count / 2).write(to: file)
        },
        Damage(testDescription: "empty", error: .corrupt) { try Data().write(to: $0) },
        Damage(testDescription: "newer version", error: .newerVersion(2)) {
            try edit($0, "\"version\":1", "\"version\":2")
        },
    ]
}

@Test(arguments: Damage.all)
func anUnreadableFileIsKeptAside(_ damage: Damage) throws {
    let folder = try TemporaryFolder()
    let file = ShowFile(url: folder.showFile)
    try file.write(numbered(1))
    try damage.damage(folder.showFile)
    let bytes = try Data(contentsOf: folder.showFile)

    guard case .unreadable(let error, let aside?) = load(folder.showFile) else {
        Issue.record("not unreadable and moved aside")
        return
    }
    #expect(error == damage.error)
    #expect(try Data(contentsOf: aside) == bytes)

    try file.write(numbered(2)) // the next save does not touch what was kept
    #expect(try Data(contentsOf: aside) == bytes)
    #expect(try loaded(folder.showFile) == 2)
}

@Test func unknownExtraKeysAreReadOver() throws {
    let folder = try TemporaryFolder()
    try ShowFile(url: folder.showFile).write(numbered(3))
    try edit(folder.showFile, "{", "{\"later\":{\"a\":[1]},")
    try edit(folder.showFile, "\"state\":{", "\"state\":{\"later\":true,")
    guard case .restored(let restored) = load(folder.showFile) else {
        Issue.record("not restored")
        return
    }
    #expect(number(of: restored.state) == 3)
    #expect(try folder.names() == ["show.json"])
}
