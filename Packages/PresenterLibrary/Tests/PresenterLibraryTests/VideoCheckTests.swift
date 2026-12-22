import AVFoundation
import Foundation
import os
import Testing
@testable import PresenterLibrary

/// A folder for one test, removed after it.
private func withClips(_ test: (TestMovie) async throws -> Void) async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try await test(TestMovie(folder: folder))
}

private func ids(_ url: URL, limits: LibraryLimits = LibraryLimits()) async -> [String] {
    await checkVideo(url, limits: limits, abandoned: AbandonedWork()).map(\.id)
}

@Test(arguments: [TestMovie.Layout.indexLast, .indexFirst, .fragmentedMP4])
func aGoodVideoGivesNoIssue(layout: TestMovie.Layout) async throws {
    try await withClips { movies in
        try await #expect(ids(movies.clip(layout: layout)) == [])
        try await #expect(ids(movies.clip(layout: layout, sound: true)) == [])
    }
}

@Test func soundBeforeThePictureIsReportedAboveATenthOfASecond() async throws {
    try await withClips { movies in
        try await #expect(ids(movies.clip(lead: 0.5, sound: true)) == ["video.sound-first"])
        try await #expect(ids(movies.clip(lead: 0.05, sound: true)) == [])
        // Without sound a late first picture loses nothing: the player starts at it.
        try await #expect(ids(movies.clip(lead: 0.5)) == [])
    }
}

@Test func aReferenceMovieIsReported() async throws {
    try await withClips { movies in
        let original = try await movies.clip()
        let reference = try await movies.reference(to: original)
        #expect(await ids(reference) == ["video.reference"])
        #expect(await ids(original) == [])
    }
}

@Test func whatCannotBePlayedIsReported() async throws {
    try await withClips { movies in
        try await #expect(ids(movies.audioOnly()) == ["video.unplayable"])
        var numbers = SeededNumbers(state: 5)
        let noise = Data((0..<20_000).map { _ in UInt8.random(in: .min ... .max, using: &numbers) })
        try await #expect(ids(file(noise, in: movies.folder, as: "mov")) == ["video.unplayable"])
        try await #expect(ids(file(Data(), in: movies.folder, as: "mov")) == ["video.unplayable"])
        #expect(await ids(movies.folder.appendingPathComponent("gone.mov")) == ["video.unplayable"])
    }
}

/// `hvc1` plays. The same video marked `hev1` does not, on this macOS, and then it is no use saying that it plays.
@Test func hevcIsANoteOfAVideoThatPlays() async throws {
    try await withClips { movies in
        let url = try await movies.clip(codec: .hevc, side: 128)
        await #expect(ids(url) == ["video.hevc"])

        var marked = try Data(contentsOf: url)
        let name = try #require(marked.range(of: Data("hvc1".utf8), options: .backwards))
        marked.replaceSubrange(name, with: Data("hev1".utf8))
        try await #expect(ids(file(marked, in: movies.folder, as: "mov")) == ["video.unplayable"])
    }
}

@Test func moreThanSixtyFramesASecondIsHeavy() async throws {
    try await withClips { movies in
        try await #expect(ids(movies.clip(frames: 60, framesPerSecond: 120)) == ["video.heavy"])
        try await #expect(ids(movies.clip(frames: 30, framesPerSecond: 60)) == [])
    }
}

@Test(arguments: [
    (CGSize(width: 1920, height: 1080), Float(30), true, false),
    (CGSize(width: 4096, height: 2304), 30, true, false),
    (CGSize(width: 2304, height: 4096), 30, true, false), // upright
    (CGSize(width: 4097, height: 2304), 30, true, true),
    (CGSize(width: 4096, height: 2305), 30, true, true),
    (CGSize(width: 5000, height: 100), 30, true, true),
    (CGSize(width: 1920, height: 1080), 60, true, false),
    (CGSize(width: 1920, height: 1080), 61, true, true),
    (CGSize(width: 1920, height: 1080), 30, false, false),
    (CGSize(width: 1080, height: 1920), 30, false, false),
    (CGSize(width: 1921, height: 1080), 30, false, true),
    (CGSize(width: 1920, height: 1081), 30, false, true),
    (CGSize(width: -5000, height: 100), 30, true, true), // numbers from a file
    (CGSize(width: CGFloat.nan, height: .infinity), .nan, true, false),
])
func heavy(size: CGSize, frameRate: Float, hasHardwareDecoder: Bool, isHeavy: Bool) {
    #expect(isHeavyVideo(size: size, frameRate: frameRate, hasHardwareDecoder: hasHardwareDecoder,
                         limits: LibraryLimits()) == isHeavy)
}

/// Where the box of this type begins: its length stands before its name.
private func boxStart(_ type: String, in data: Data) throws -> Int {
    try #require(data.range(of: Data(type.utf8))).lowerBound - 4
}

@Test(arguments: [TestMovie.Layout.indexLast, .indexFirst, .fragmentedMP4])
func aCutVideoIsTruncated(layout: TestMovie.Layout) async throws {
    try await withClips { movies in
        let whole = try Data(contentsOf: try await movies.clip(layout: layout))
        let frames = try boxStart("mdat", in: whole)
        let header = try boxStart(layout == .fragmentedMP4 ? "moof" : "moov", in: whole)
        // In the frames, one byte short, and inside the header of a box.
        let cuts = [frames + 20, whole.count - 1, header + 2, header + 5, header + 8, frames + 6]
        for count in cuts {
            let found = try await ids(file(whole.prefix(count), in: movies.folder, as: "mov"))
            #expect(found.first == "video.truncated", "cut to \(count) of \(whole.count) bytes: \(found)")
        }
        // Anywhere else it is at least never called good.
        for count in [6, whole.count / 3, whole.count / 2] {
            let found = try await ids(file(whole.prefix(count), in: movies.folder, as: "mov"))
            #expect(!found.isEmpty, "cut to \(count) of \(whole.count) bytes")
        }
    }
}

@Test func aBoxThatLiesAboutItsLengthIsReported() async throws {
    try await withClips { movies in
        let whole = try Data(contentsOf: try await movies.clip())
        let index = try boxStart("moov", in: whole)

        func found(length: [UInt8]) async throws -> [String] {
            var data = whole
            data.replaceSubrange(index..<index + length.count, with: length)
            return try await ids(file(data, in: movies.folder, as: "mov"))
        }
        #expect(try await found(length: [0xFF, 0xFF, 0xFF, 0xFF]).first == "video.truncated")
        #expect(try await found(length: [0, 0, 0, 3]).first == "file.damaged")
    }
}

@Test(.timeLimit(.minutes(2)))
func mutatedMoviesNeverTrapOrOutlastTheDeadline() async throws {
    try await withClips { movies in
        let whole = try Data(contentsOf: try await movies.clip(frames: 5, sound: true))
        var numbers = SeededNumbers(state: 2026)
        let abandoned = AbandonedWork()
        let url = movies.folder.appendingPathComponent("mutated.mov")
        var slowest = Duration.zero
        var flagged = 0
        for _ in 0..<500 {
            try mutated(whole, using: &numbers).write(to: url)
            let began = ContinuousClock.now
            let found = await checkVideo(url, abandoned: abandoned)
            slowest = max(slowest, ContinuousClock.now - began)
            #expect(!found.contains(.checkTimeout))
            if !found.isEmpty { flagged += 1 }
        }
        #expect(abandoned.count == 0)
        #expect(flagged > 0 && flagged < 500) // the changes reach the check, and do not all spoil the file
        print("slowest of 500 mutated movies: \(slowest)")
    }
}

/// The deadline with a fake that never answers to cancellation.
@Test func aCheckThatHangsEndsWithATimeout() async {
    let gate = DispatchSemaphore(value: 0)
    let abandoned = AbandonedWork()
    let found = await issuesWithin(seconds: 0.2, abandoned: abandoned) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                _ = gate.wait(timeout: .now() + 5)
                continuation.resume()
            }
        }
        return []
    }
    gate.signal()
    #expect(found == [.checkTimeout])
    #expect(abandoned.count == 1)
}

@Test func aCancelledCheckGivesNothing() async throws {
    try await withClips { movies in
        let url = try await movies.clip()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await checkVideo(url, abandoned: AbandonedWork())
        }
        #expect(await task.value == [])
    }
}

// MARK: - Sound that this Mac cannot decode

extension TestMovie {
    /// The bytes of a clip with sound in `tracks` tracks, of which the first `unknown` carry the name of a format that
    /// no Mac has: listed and enabled like WMA in a `.mov`, and not decodable.
    func clipWithSound(unknown: Int, of tracks: Int = 1, lead: Double = 0) async throws -> Data {
        let url = try await clip(lead: lead, sound: true, soundTracks: tracks)
        var data = try Data(contentsOf: url)
        for _ in 0..<unknown {
            let name = try #require(data.range(of: Data("lpcm".utf8)), "no sound of the expected format")
            data.replaceSubrange(name, with: Data("zzzz".utf8))
        }
        return data
    }
}

@Test func theRowForSoundThatCannotBePlayedIsThatOfTheCatalogue() {
    catalogue(issue: .videoSoundUnplayable, id: "video.sound-unplayable", severity: .amber,
              text: "The sound of this video cannot be played on this Mac.")
}

@Test func soundThatCannotBeDecodedIsReported() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let movies = TestMovie(folder: folder)
    let url = folder.appendingPathComponent("patched.mov")
    func found(_ data: Data) async throws -> [PreflightIssue] {
        try data.write(to: url)
        return await checkVideo(url)
    }

    #expect(try await found(movies.clipWithSound(unknown: 1)) == [.videoSoundUnplayable])
    // Sound that is not heard at all does not also start too early.
    #expect(try await found(movies.clipWithSound(unknown: 1, lead: 0.5)) == [.videoSoundUnplayable])
    #expect(try await found(movies.clipWithSound(unknown: 2, of: 2)) == [.videoSoundUnplayable])
    // With one track that plays, the video has sound.
    #expect(try await found(movies.clipWithSound(unknown: 1, of: 2)) == [])
}
