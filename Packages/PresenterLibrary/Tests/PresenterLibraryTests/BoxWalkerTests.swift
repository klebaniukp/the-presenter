import Foundation
import Testing
@testable import PresenterLibrary

private func bytes(_ value: UInt64, count: Int) -> [UInt8] {
    (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

/// A box of `type` with `content` bytes, announcing `length` if given.
private func box(_ type: String, content: Int = 0, length: UInt32? = nil) -> [UInt8] {
    bytes(UInt64(length ?? UInt32(8 + content)), count: 4) + Array(type.utf8) + [UInt8](repeating: 0xAB, count: content)
}

/// A box that gives its length in 8 bytes after the type.
private func largeBox(_ type: String, content: Int = 0, length: UInt64? = nil) -> [UInt8] {
    bytes(1, count: 4) + Array(type.utf8) + bytes(length ?? UInt64(16 + content), count: 8)
        + [UInt8](repeating: 0xAB, count: content)
}

private let start = box("ftyp", content: 8)
private let index = box("moov", content: 24)

struct Layout: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let bytes: [UInt8]
    let expected: FileStructure

    init(_ name: String, _ bytes: [UInt8], _ expected: FileStructure) {
        testDescription = name
        self.bytes = bytes
        self.expected = expected
    }
}

@Test(arguments: [
    Layout("two boxes", start + index, .whole),
    Layout("a 64-bit length", start + largeBox("mdat", content: 10) + index, .whole),
    Layout("length 0, to the end", start + box("mdat", content: 30, length: 0), .whole),
    Layout("length 0 as the first box", box("mdat", content: 30, length: 0), .whole),
    Layout("length larger than the file", start + box("mdat", content: 30, length: 1_000), .cut),
    Layout("length one byte too large", start + box("mdat", content: 30, length: 39), .cut),
    Layout("the largest 32-bit length", start + box("mdat", length: .max), .cut),
    Layout("first box cut", Array(box("ftyp", content: 8).prefix(12)), .cut),
    Layout("length 2, smaller than the header", start + box("mdat", content: 30, length: 2), .broken),
    Layout("length 7, smaller than the header", start + box("mdat", content: 30, length: 7), .broken),
    Layout("64-bit length too large", start + largeBox("mdat", content: 10, length: 1 << 62), .cut),
    Layout("64-bit length that overflows", start + largeBox("mdat", content: 10, length: .max), .cut),
    Layout("64-bit length smaller than its header", start + largeBox("mdat", content: 10, length: 15), .broken),
    Layout("64-bit length of 0", start + largeBox("mdat", content: 10, length: 0), .broken),
    Layout("cut inside the 64-bit length", start + Array(largeBox("mdat", content: 10).prefix(12)), .cut),
    Layout("cut inside a header", start + Array(index.prefix(6)), .cut),
    Layout("cut after two zero bytes of a header", start + Array(index.prefix(2)), .cut),
    Layout("zeros after the index", start + index + [0, 0, 0, 0], .whole),
    Layout("part of a box after the index", start + index + Array(box("free", content: 4).prefix(5)), .cut),
    Layout("a cut box after the index", start + index + box("mdat", content: 4, length: 100), .cut),
    Layout("other data after the index", start + index + [0x99, 0x98, 0x97, 0x96, 0x95, 0x94, 0x93, 0x92, 0x91], .whole),
    Layout("other data before the index", start + [0x99, 0x98, 0x97, 0x96, 0x95, 0x94, 0x93, 0x92, 0x91], .cut),
    Layout("not a box file", Array("RIFF....AVI LIST".utf8), .unknown),
    Layout("too short to tell", [0, 0, 0], .unknown),
    Layout("empty", [], .whole),
])
func boxes(layout: Layout) throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bytesOfFile = try #require(FileBytes(try file(Data(layout.bytes), in: folder)))
    #expect(boxStructure(of: bytesOfFile, maxBoxes: 100) == layout.expected)
}

@Test func theWalkStopsAtItsLimitAndWhenCancelled() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let many = start + Array([[UInt8]](repeating: box("free"), count: 20_000).joined())
    let bytesOfFile = try #require(FileBytes(try file(Data(many), in: folder)))
    #expect(boxStructure(of: bytesOfFile, maxBoxes: 100) == .broken)
    #expect(boxStructure(of: bytesOfFile, maxBoxes: 100_000) == .whole)
    #expect(boxStructure(of: bytesOfFile, maxBoxes: 100_000, isCancelled: { true }) == .broken)
}

/// Longer than one window of the reader.
@Test func readingAcrossWindows() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var content = [UInt8](repeating: 0, count: 200_000)
    content[65_534...65_537] = [1, 2, 3, 4]
    content[150_000] = 9
    let reader = try #require(FileBytes(try file(Data(content), in: folder)))
    #expect(reader.size == 200_000)
    #expect(reader.read(at: 65_534, count: 4) == [1, 2, 3, 4])
    #expect(reader.index(of: 9, from: 0) == 150_000)
    #expect(reader.index(of: 9, from: 150_001) == nil)
    #expect(reader.index(of: 1, from: 0) == 65_534)
    #expect(reader.byte(at: 200_000) == nil)
    #expect(reader.read(at: 199_999, count: 2) == nil)
    #expect(reader.read(at: .max, count: 8) == nil)
    #expect(reader.byte(at: .max) == nil)
}
