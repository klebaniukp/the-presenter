import Darwin
import Foundation
import Testing
@testable import PresenterLibrary

private let megabyte: Int64 = 1_000_000
private let text = Data(String(repeating: "Speakers advance slides with a clicker. ", count: 200).utf8)

/// Runs `body` with a new folder, removed afterwards.
private func inFolder<Result>(_ body: (URL) throws -> Result) throws -> Result {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    return try body(folder)
}

private func opened<Result>(_ data: Data, limits: LibraryLimits = LibraryLimits(),
                            _ body: (ZipReader) throws -> Result) throws -> Result {
    try inFolder { folder in
        let url = folder.appendingPathComponent("test.zip")
        try data.write(to: url)
        return try body(ZipReader(url, limits: limits))
    }
}

/// The first entry's content.
private func firstContent(_ zip: TestZip, limit: Int64 = megabyte) throws -> Data {
    try opened(zip.data) { try $0.read(#require($0.entries.first), limit: limit) }
}

private func edited(_ entry: TestZip.Entry, _ edit: (inout TestZip.Entry) -> Void) -> TestZip {
    var entry = entry
    edit(&entry)
    return TestZip([entry])
}

private func ended(_ edit: (inout TestZip.End) -> Void) -> TestZip {
    var zip = TestZip([TestZip.Entry("a.xml", text)])
    edit(&zip.end)
    return zip
}

private func memory() -> (resident: Int64, virtual: Int64) {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let port = task_self_trap()
    defer { mach_port_deallocate(port, port) }
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(port, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    #expect(result == KERN_SUCCESS)
    return (Int64(info.resident_size), Int64(info.virtual_size))
}

/// The most that memory grew while `work` ran, as seen at its ticks. Other tests share the process, so the smallest
/// of three runs counts.
private func growth(_ work: (_ tick: @escaping () -> Void) throws -> Void) rethrows -> (resident: Int64, virtual: Int64) {
    var least = (resident: Int64.max, virtual: Int64.max)
    for _ in 0..<3 {
        let before = memory()
        var most = before
        let look = {
            let now = memory()
            most = (max(most.resident, now.resident), max(most.virtual, now.virtual))
        }
        try work(look)
        look()
        least = (min(least.resident, most.resident - before.resident),
                 min(least.virtual, most.virtual - before.virtual))
    }
    return least
}

/// One at a time, because some measure memory or time.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct ZipReaderTests {
    // MARK: Good archives

    @Test func storedAndDeflatedEntriesAreRead() throws {
        let long = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 * $0 / 7) })
        var zip = TestZip([TestZip.Entry("[Content_Types].xml", text), TestZip.Entry("ppt/", Data(), isDeflated: false),
                           TestZip.Entry("ppt/media/é.bin", long, isDeflated: false), TestZip.Entry("long", long),
                           TestZip.Entry("empty", Data())])
        zip.end.comment = Data("a comment".utf8)
        try opened(zip.data) { reader in
            #expect(reader.entries.map(\.name) == ["[Content_Types].xml", "ppt/", "ppt/media/é.bin", "long", "empty"])
            #expect(reader.entries.map(\.size) == [UInt64(text.count), 0, 300_000, 300_000, 0])
            let contents = try reader.entries.map { try reader.read($0, limit: megabyte) }
            #expect(contents == [text, Data(), long, long, Data()])
            #expect(reader.entry(named: "PPT/media/E\u{301}.bin") == reader.entries[2])
            #expect(reader.entry(named: "absent") == nil)
        }
        try opened(TestZip([]).data) { #expect($0.entries.isEmpty) }
    }

    @Test func sizesMayFollowTheContent() throws {
        let zip = edited(TestZip.Entry("a", text)) { $0.flags |= 1 << 3; $0.localChecksum = 0; $0.localSize = 0 }
        #expect(try firstContent(zip) == text)
    }

    @Test func extractWritesOnlyTheChosenFile() throws {
        try inFolder { folder in
            let archive = folder.appendingPathComponent("test.zip")
            try TestZip([TestZip.Entry("ppt/media/movie.mp4", text), edited(TestZip.Entry("bad", text)) { $0.checksum ^= 1 }
                    .entries[0]]).data.write(to: archive)
            let target = folder.appendingPathComponent("target")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            let reader = try ZipReader(archive)
            let entry = reader.entries[0]

            let file = try reader.extract(entry, to: "video-1.mp4", in: target, limit: megabyte)
            #expect(try Data(contentsOf: file) == text)
            #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
            // An existing file is neither overwritten nor removed.
            #expect(throws: ZipError.notWritable) { try reader.extract(entry, to: "video-1.mp4", in: target, limit: megabyte) }
            #expect(try Data(contentsOf: file) == text)
            for name in ["../out", "/out", "..", ".", "", "a/b", "a\0b"] {
                #expect(throws: ZipError.notWritable) { try reader.extract(entry, to: name, in: target, limit: megabyte) }
            }
            // A link is not followed, as the file or as the folder.
            let link = target.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("out"))
            #expect(throws: ZipError.notWritable) { try reader.extract(entry, to: "link", in: target, limit: megabyte) }
            let folderLink = folder.appendingPathComponent("folder-link")
            try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: target)
            #expect(throws: ZipError.notWritable) { try reader.extract(entry, to: "new", in: folderLink, limit: megabyte) }
            // Nothing stays after a failure, also one of the caller's.
            #expect(throws: ZipError.wrongChecksum) { try reader.extract(reader.entries[1], to: "new", in: target, limit: megabyte) }
            #expect(throws: ZipError.entryTooLarge) { try reader.extract(entry, to: "new", in: target, limit: 10) }
            var ticks = 0
            #expect(throws: CancellationError.self) {
                try reader.extract(entry, to: "new", in: target, limit: megabyte) {
                    ticks += 1
                    if ticks == 3 { throw CancellationError() }
                }
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).sorted() == ["link", "video-1.mp4"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
                == ["folder-link", "target", "test.zip"])
        }
    }

    // MARK: Refusals

    @Test(arguments: ["../a", "a/../b", "a/..", "..", "/a", "/", "", "a\\b", "..\\a", "a\0b", "a//b", "./a", "a/\u{301}/../b",
                      String(repeating: "n", count: 1025)])
    func unsafeNamesAreRefused(name: String) {
        #expect(throws: ZipError.unsafeName) { try firstContent(TestZip([TestZip.Entry(name, text)])) }
    }

    @Test func namesAreCheckedAsBytes() throws {
        #expect(throws: ZipError.unsafeName) {
            try firstContent(TestZip([TestZip.Entry(Data([0x61, 0xFF, 0x62]), text)]))
        }
        for name in ["..a", "a..", "a/...", String(repeating: "n", count: 1024)] {
            #expect(try firstContent(TestZip([TestZip.Entry(name, text)])) == text)
        }
    }

    @Test(arguments: [("a/b.xml", "a/b.xml"), ("a/b.xml", "A/B.XML"), ("é", "e\u{301}"), ("É", "e\u{301}"), ("ß", "SS")])
    func sameNamesAreRefused(first: String, second: String) {
        #expect(throws: ZipError.sameName) {
            try firstContent(TestZip([TestZip.Entry(first, text), TestZip.Entry("other", text), TestZip.Entry(second, text)]))
        }
    }

    @Test func entriesThatAreNotPlainAreRefused() {
        func refusal(_ expected: ZipError, _ edit: (inout TestZip.Entry) -> Void,
                     sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(throws: expected, sourceLocation: sourceLocation) {
                try firstContent(edited(TestZip.Entry("a", text), edit))
            }
        }
        refusal(.link) { $0.attributes = 0o120_777 << 16 }
        refusal(.encrypted) { $0.flags |= 1 }
        refusal(.encrypted) { $0.flags |= 1 << 6 }
        refusal(.encrypted) { $0.flags |= 1 << 13 }
        refusal(.encrypted) { $0.localFlags = 1 }
        for method: UInt16 in [1, 6, 9, 12, 14, 93, 95, 99, .max] { refusal(.unsupportedMethod) { $0.method = method } }
        refusal(.severalDisks) { $0.disk = 1 }
        refusal(.headerMismatch) { $0.localName = Data("b".utf8) }
        refusal(.headerMismatch) { $0.localName = Data("ab".utf8) }
        refusal(.headerMismatch) { $0.localMethod = 0 }
        refusal(.headerMismatch) { $0.localChecksum = 1 }
        refusal(.headerMismatch) { $0.localChecksum = 0 }
        refusal(.headerMismatch) { $0.localSize = 1 }
        refusal(.headerMismatch) { $0.localSize = 1; $0.flags |= 1 << 3 }
        refusal(.headerMismatch) { $0.offset = 1 }
        refusal(.headerMismatch) { $0.method = 0 } // stored, with two sizes
        refusal(.outsideFile) { $0.offset = 1 << 20 }
        refusal(.outsideFile) { $0.offset = .max }
        refusal(.outsideFile) { $0.packedSize += 1 }
        refusal(.outsideFile) { $0.localExtraSize = 1 }
        refusal(.outsideFile) { $0.isZip64 = true; $0.packedSize = .max }
        refusal(.unpacksTooLarge) { $0.isZip64 = true; $0.size = .max }
    }

    @Test(arguments: [false, true])
    func falseEndRecordsAreRefused(isZip64: Bool) {
        func refusal(_ expected: ZipError, _ edit: (inout TestZip.End) -> Void,
                     sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(throws: expected, sourceLocation: sourceLocation) {
                try firstContent(ended { $0.isZip64 = isZip64; edit(&$0) })
            }
        }
        refusal(.severalDisks) { $0.disk = 1 }
        refusal(.severalDisks) { $0.directoryDisk = 1 }
        refusal(.severalDisks) { $0.countHere = 0 }
        refusal(.damaged) { $0.count = 2 }
        refusal(.damaged) { $0.count = 0 }
        refusal(.damaged) { $0.size = 40 }
        refusal(.outsideFile) { $0.size = 1 << 20 }
        refusal(.outsideFile) { $0.offset = 1 << 20 }
        refusal(.damaged) { $0.offset = 0 }
        guard isZip64 else { return }
        refusal(.severalDisks) { $0.disks = 2 }
        refusal(.tooManyEntries) { $0.count = .max }
        refusal(.outsideFile) { $0.size = .max }
        refusal(.outsideFile) { $0.offset = .max }
        refusal(.outsideFile) { $0.offset = 1; $0.size = .max }
        refusal(.outsideFile) { $0.recordOffset = .max }
        refusal(.damaged) { $0.recordOffset = 0 }
        refusal(.damaged) { $0.recordSize = 45 }
        refusal(.damaged) { $0.recordSize = .max }
    }

    @Test func whatIsNotAZipIsRefused() throws {
        for data in [Data(), Data("PK".utf8), text, ended { _ in }.data + Data([0])] {
            #expect(throws: ZipError.damaged) { try opened(data) { _ in } }
        }
        try inFolder { folder in
            #expect(throws: ZipError.unreadable) { try ZipReader(folder) }
            #expect(throws: ZipError.unreadable) { try ZipReader(folder.appendingPathComponent("absent")) }
            let pipe = folder.appendingPathComponent("pipe")
            #expect(mkfifo(pipe.path, 0o600) == 0)
            #expect(throws: ZipError.unreadable) { try ZipReader(pipe) }
        }
    }

    // MARK: Contents that are not as declared

    @Test func contentsMustBeAsDeclared() {
        #expect(throws: ZipError.wrongChecksum) { try firstContent(edited(TestZip.Entry("a", text)) { $0.checksum ^= 1 }) }
        #expect(throws: ZipError.wrongChecksum) {
            try firstContent(edited(TestZip.Entry("a", text, isDeflated: false)) { $0.packed[10] ^= 1 })
        }
        for size in [0, 1, text.count - 1] {
            #expect(throws: ZipError.moreThanDeclared) {
                try firstContent(edited(TestZip.Entry("a", text)) { $0.size = UInt64(size) })
            }
        }
        #expect(throws: ZipError.lessThanDeclared) { try firstContent(edited(TestZip.Entry("a", text)) { $0.size += 1 }) }
        #expect(throws: ZipError.damaged) { // the stream is cut
            try firstContent(edited(TestZip.Entry("a", text)) { $0.packedSize -= 5 })
        }
        #expect(throws: ZipError.damaged) {
            try firstContent(edited(TestZip.Entry("a", text)) { $0.packed = Data(repeating: 0xFF, count: $0.packed.count) })
        }
        #expect(throws: ZipError.entryTooLarge) {
            try firstContent(TestZip([TestZip.Entry("a", text)]), limit: Int64(text.count) - 1)
        }
        #expect(throws: ZipError.entryTooLarge) { try firstContent(TestZip([TestZip.Entry("a", text)]), limit: -1) }
    }

    @Test func fileCutAfterOpeningIsTold() throws {
        try inFolder { folder in
            let url = folder.appendingPathComponent("test.zip")
            try TestZip([TestZip.Entry("a", text, isDeflated: false)]).data.write(to: url)
            let reader = try ZipReader(url)
            #expect(truncate(url.path, 100) == 0)
            #expect(throws: ZipError.damaged) { try reader.read(reader.entries[0], limit: megabyte) }
        }
    }

    // MARK: Limits

    @Test func entryCountIsLimited() throws {
        let entries = (0..<20_001).map { TestZip.Entry("ppt/slides/slide\($0).xml", Data(), isDeflated: false) }
        #expect(throws: ZipError.tooManyEntries) { try opened(TestZip(entries).data) { _ in } }
        let count = try opened(TestZip(Array(entries.dropLast())).data) { $0.entries.count }
        #expect(count == 20_000)
    }

    @Test func directorySizeIsLimited() throws {
        var limits = LibraryLimits()
        let zip = TestZip([TestZip.Entry("a", text)])
        limits.zipDirectoryBytes = Int64(zip.parts.directory.count)
        try opened(zip.data, limits: limits) { _ in }
        limits.zipDirectoryBytes -= 1
        #expect(throws: ZipError.directoryTooLarge) { try opened(zip.data, limits: limits) { _ in } }
    }

    /// Only sizes are declared here; nothing large is ever unpacked, also if the limit were missing.
    @Test func declaredTotalIsLimited() throws {
        func open(_ sizes: [UInt64], limits: LibraryLimits = LibraryLimits()) throws {
            try opened(TestZip(sizes.enumerated().map { index, size in
                edited(TestZip.Entry("\(index)", Data())) { $0.isZip64 = true; $0.size = size }.entries[0]
            }).data, limits: limits) { _ in }
        }
        try open([1_000_000_000])
        #expect(throws: ZipError.unpacksTooLarge) { try open([1_000_000_000, 1]) } // the ratio
        var limits = LibraryLimits()
        limits.unpackedRatio = .max
        try open([20_000_000_000], limits: limits)
        #expect(throws: ZipError.unpacksTooLarge) { try open([20_000_000_000, 1], limits: limits) }
        #expect(throws: ZipError.unpacksTooLarge) { try open([.max, .max], limits: limits) }
    }

    /// The bombs hold 256 MB of zeros at most, so a missing limit fails the test and does not exhaust the Mac.
    @Test func bombStopsAtTheLimit() throws {
        let zeros = Data(count: 1_048_576)
        var bomb = TestZip.Entry("bomb", Data())
        bomb.packed = deflated(zeros, times: 256)
        bomb.packedSize = UInt64(bomb.packed.count)
        bomb.checksum = checksumOf(zeros, times: 256)
        bomb.size = 256 * 1_048_576
        var liar = bomb
        liar.name = Data("liar".utf8)
        liar.size = 20 * 1_048_576
        #expect(bomb.packed.count < 1_000_000)

        try inFolder { folder in
            let url = folder.appendingPathComponent("test.zip")
            try TestZip([bomb, liar]).data.write(to: url)
            let reader = try ZipReader(url)
            let limit = LibraryLimits().xmlPartBytes
            let grown = growth { tick in
                #expect(throws: ZipError.entryTooLarge) { try reader.read(reader.entries[0], limit: limit, tick: tick) }
                #expect(throws: ZipError.moreThanDeclared) { try reader.read(reader.entries[1], limit: limit, tick: tick) }
                #expect(throws: ZipError.moreThanDeclared) {
                    try reader.extract(reader.entries[1], to: "video", in: folder, limit: 1 << 40, tick: tick)
                }
            }
            #expect(grown.resident < 64 * megabyte)

            // The same archive is refused whole when the total or the ratio is above the limit.
            var limits = LibraryLimits()
            limits.unpackedRatioBytes = 10 * megabyte
            #expect(throws: ZipError.unpacksTooLarge) { try ZipReader(url, limits: limits) }
        }
    }

    /// Reserved memory shows in the virtual size, before anything touches it.
    @Test func declaredSizeReservesNoMemory() throws {
        let zip = edited(TestZip.Entry("a", text)) { $0.isZip64 = true; $0.size = 16_000_000_000 }
        var limits = LibraryLimits()
        limits.unpackedRatio = .max
        try opened(zip.data, limits: limits) { reader in
            let grown = growth { tick in
                #expect(throws: ZipError.lessThanDeclared) {
                    try reader.read(reader.entries[0], limit: 1 << 40, tick: tick)
                }
            }
            #expect(grown.virtual < 4_000 * megabyte)
        }
    }

    // MARK: ZIP64

    @Test func zip64IsRead() throws {
        var zip = TestZip([TestZip.Entry("a", text), TestZip.Entry("b", text, isDeflated: false)])
        zip.end.isZip64 = true
        #expect(try firstContent(zip) == text)
        zip.entries[0].isZip64 = true
        zip.entries[1].isZip64 = true
        #expect(try opened(zip.data) { try $0.read($0.entries[1], limit: megabyte) } == text)
        zip.end.isZip64 = false
        #expect(try firstContent(zip) == text)
    }

    @Test func missingOrDoubleZip64FieldIsRefused() {
        // Full sizes without the field: 0xFFFF_FFFF is what a ZIP64 entry holds.
        #expect(throws: ZipError.damaged) { try firstContent(edited(TestZip.Entry("a", text)) { $0.size = 0xFFFF_FFFF }) }
        #expect(throws: ZipError.damaged) {
            try firstContent(edited(TestZip.Entry("a", text)) {
                $0.isZip64 = true
                $0.extra = Data([1, 0, 8, 0, 1, 0, 0, 0, 0, 0, 0, 0])
            })
        }
    }

    @Test func offsetsAbove4GBAreRead() throws {
        try inFolder { folder in
            let url = folder.appendingPathComponent("test.zip")
            var zip = TestZip([TestZip.Entry("a", text)])
            zip.origin = 5_000_000_000 // a hole: takes no space
            zip.end.isZip64 = true
            try Data().write(to: url)
            let file = try FileHandle(forWritingTo: url)
            try file.seek(toOffset: zip.origin)
            try file.write(contentsOf: zip.data)
            try file.close()
            let reader = try ZipReader(url)
            #expect(try reader.read(reader.entries[0], limit: megabyte) == text)
        }
    }

    // MARK: Hostile bytes

    /// Reads and extracts everything. Whether it was all right; other errors than `ZipError` are thrown on.
    private func isReadable(_ data: Data, at url: URL, target: URL) throws -> Bool {
        try data.write(to: url)
        do {
            let reader = try ZipReader(url)
            for (index, entry) in reader.entries.enumerated() {
                _ = try reader.read(entry, limit: megabyte)
                _ = try reader.extract(entry, to: "\(index)", in: target, limit: megabyte)
            }
            return true
        } catch is ZipError {
            return false
        }
    }

    private func small(isZip64: Bool) -> TestZip {
        var zip = TestZip([TestZip.Entry("[Content_Types].xml", text.prefix(100)), TestZip.Entry("ppt/", Data(), isDeflated: false),
                           TestZip.Entry("ppt/a.bin", text.prefix(60), isDeflated: false)])
        zip.entries[0].comment = Data("note".utf8)
        zip.entries[0].extra = Data([0x20, 0xA2, 2, 0, 0, 0])
        zip.end.isZip64 = isZip64
        for index in zip.entries.indices { zip.entries[index].isZip64 = isZip64 }
        return zip
    }

    @Test(arguments: [false, true])
    func cutArchivesFailWithoutTrap(isZip64: Bool) throws {
        try inFolder { folder in
            let url = folder.appendingPathComponent("test.zip")
            let target = folder.appendingPathComponent("target")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            func isGood(_ data: Data) throws -> Bool {
                defer {
                    for name in (try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? [] {
                        try? FileManager.default.removeItem(at: target.appendingPathComponent(name))
                    }
                }
                return try isReadable(data, at: url, target: target)
            }

            let zip = small(isZip64: isZip64)
            let whole = zip.data
            #expect(try isGood(whole))
            for count in 0..<whole.count { #expect(try !isGood(whole.prefix(count)), "first \(count) bytes") }

            // With a true end record after the cut, the cut is met inside the contents, headers and records.
            let (contents, directory, _) = zip.parts
            for count in 0..<directory.count {
                var cut = zip
                cut.end.size = UInt64(count)
                let data = contents + directory.prefix(count) + cut.parts.end
                #expect(try !isGood(data), "directory of \(count) bytes")
            }
            for count in 0..<contents.count {
                var cut = zip
                cut.end.offset = UInt64(count)
                cut.end.recordOffset = UInt64(count + directory.count)
                let data = contents.prefix(count) + directory + cut.parts.end
                #expect(try !isGood(data), "contents of \(count) bytes")
            }
        }
    }

    /// Repeat a failure, or try another seed, with PRESENTER_ZIP_SEED=<number>.
    @Test func mutatedArchivesFailWithoutTrap() throws {
        let seed = ProcessInfo.processInfo.environment["PRESENTER_ZIP_SEED"].flatMap { UInt64($0) } ?? 20_261_222
        var numbers = SeededNumbers(state: seed)
        let archives = [small(isZip64: false).data, small(isZip64: true).data]
        let start = ContinuousClock.now
        var readable = 0
        try inFolder { folder in
            let url = folder.appendingPathComponent("test.zip")
            let target = folder.appendingPathComponent("target")
            for round in 0..<2_000 {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                var data = archives[round % archives.count]
                for _ in 0..<Int.random(in: 1...4, using: &numbers) {
                    let position = Int.random(in: 0..<data.count, using: &numbers)
                    switch Int.random(in: 0..<4, using: &numbers) {
                    case 0: data[position] = [0, 1, 0x7F, 0x80, 0xFF].randomElement(using: &numbers) ?? 0
                    case 1: data[position] ^= 1 << UInt8.random(in: 0..<8, using: &numbers)
                    case 2: // a whole number at once
                        for index in position..<min(position + 4, data.count) { data[index] = 0xFF }
                    default: data[position] = UInt8.random(in: 0...255, using: &numbers)
                    }
                }
                if try isReadable(data, at: url, target: target) { readable += 1 }
                let names = try FileManager.default.contentsOfDirectory(atPath: target.path)
                #expect(Set(names).isSubset(of: ["0", "1", "2"]), "seed \(seed), round \(round)")
                #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["target", "test.zip"],
                        "seed \(seed), round \(round)")
                try FileManager.default.removeItem(at: target)
            }
        }
        let time = ContinuousClock.now - start
        print("mutatedArchivesFailWithoutTrap: \(time)")
        #expect(time < .seconds(60), "seed \(seed)") // only catches a hang
        #expect((1..<2_000).contains(readable), "seed \(seed)") // some changes, as to a time, do no harm
    }

    // MARK: A real archive

    private static let zipTool = "/usr/bin/zip"

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: zipTool), "/usr/bin/zip is not on this Mac"))
    func archiveOfTheZipToolIsRead() throws {
        try inFolder { folder in
            let source = folder.appendingPathComponent("source")
            let media = source.appendingPathComponent("ppt/media")
            try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
            var numbers = SeededNumbers(state: 1)
            let noise = Data((0..<200_000).map { _ in UInt8.random(in: 0...255, using: &numbers) })
            let files = ["ppt/a.xml": text, "ppt/media/noise.bin": noise, "ppt/empty": Data(),
                         "ppt/long.xml": Data((0..<100).flatMap { _ in text })]
            for (name, content) in files { try content.write(to: source.appendingPathComponent(name)) }

            let archive = folder.appendingPathComponent("test.zip")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: Self.zipTool)
            process.arguments = ["-q", "-r", archive.path, "ppt"]
            process.currentDirectoryURL = source
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)

            let reader = try ZipReader(archive)
            #expect(Set(reader.entries.map(\.name)) == Set(files.keys).union(["ppt/", "ppt/media/"]))
            for (name, content) in files {
                #expect(try reader.read(#require(reader.entry(named: name)), limit: 10 * megabyte) == content)
            }
        }
    }
}

/// The name that the caller chooses is one component by its bytes.
@Test(arguments: ["a/\u{301}b", "a\u{600}/b", "../\u{301}x", "..", "a/b"])
func extractTakesOnlyOneComponent(name: String) throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = folder.appendingPathComponent("test.zip")
    try TestZip([TestZip.Entry("a", Data("content".utf8))]).data.write(to: archive)
    let reader = try ZipReader(archive)
    let entry = try #require(reader.entries.first)
    #expect(throws: ZipError.notWritable) { try reader.extract(entry, to: name, in: folder, limit: 100) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["test.zip"])
}
