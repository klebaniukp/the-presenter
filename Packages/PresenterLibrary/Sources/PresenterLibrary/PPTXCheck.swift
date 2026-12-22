import Foundation

/// The file checks of a PowerPoint deck from a stranger. Nothing of it is opened, launched or fetched, and the only
/// thing unpacked is one embedded video at a time, into `job.work` under a name of ours, removed as soon as it has
/// been looked at. Every step ends: by a limit, by a deadline or by a watchdog. Text from the deck reaches an issue
/// only cleaned, and no log.
///
/// Green means that these checks passed, not that PowerPoint has opened the deck.
package struct PPTXCheck: Sendable {
    typealias VideoCheck = @Sendable (URL, LibraryLimits, AbandonedWork) async -> [PreflightIssue]

    /// `VideoOverlays.limit` of the players: how many videos of one slide safe mode plays.
    private static let safeModeVideos = 8
    private static let namedFonts = 10
    private static let namedSlides = 10
    /// What an extracted video may be called. The player goes by the extension.
    private static let videoExtensions = ["mp4", "m4v", "mov", "avi", "mpg", "mpeg", "3gp", "3g2"]
    private static let windowsExtensions: Set<String> = ["wmv", "asf", "wma"]
    /// The first 16 bytes of an ASF file, which WMV and WMA are.
    private static let asfHeader: [UInt8] = [0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
                                             0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C]
    /// What a password-protected deck and an old binary one begin with.
    private static let oleHeader: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0]
    /// Names in Microsoft's own files that are no fonts to install.
    package static let placeholderFonts: Set<String> = ["ms shell dlg", "ms shell dlg 2", "system font regular"]

    var limits = LibraryLimits()
    var fonts = FontCatalogue.shared
    var abandoned = AbandonedWork.shared
    var freeSpace: @Sendable (URL) throws -> Int64 = FileCopier.freeSpace
    var videoCheck: VideoCheck = { await checkVideo($0, limits: $1, abandoned: $2) }

    /// `slideCount` counts hidden slides too, and is nil when the deck was not read.
    func check(_ job: ProcessingJob) async throws(CancellationError)
        -> (report: PreflightReport, slideCount: Int?) {
        do {
            let content = job.content
            if try await beginsAsOLE(content) {
                let isOld = ["ppt", "pps"].contains(content.pathExtension.lowercased())
                return (PreflightReport(issues: [isOld ? Self.oldFormat : Self.lockedOrOld], isComplete: false), nil)
            }
            let deck = try await read(content)
            job.progress(0.5)
            let media = try await mediaIssues(deck, job)
            let issues = deck.issues + media.issues
            job.progress(1)
            return (Self.report(issues, isTimedOut: media.isTimedOut), deck.facts.listedSlides)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return (Self.report([Self.issue(for: error)]), nil)
        }
    }

    /// The check is not complete when a part of the deck was not looked at.
    private static func report(_ issues: [PreflightIssue], isTimedOut: Bool = false) -> PreflightReport {
        let unfinished = [damaged, suspicious, partlyChecked, .checkTimeout].map(\.id) + [videoUncheckedID]
        return PreflightReport(issues: issues,
                               isComplete: !isTimedOut && !issues.contains { unfinished.contains($0.id) })
    }

    // MARK: Reading

    private struct Deck: Sendable {
        let reader: ZipReader
        let facts: PPTXFacts
        let issues: [PreflightIssue] // those that follow from the facts alone
    }

    /// The deck takes longer than the deadline.
    private struct TimeIsUp: Error {}
    /// A limit on the embedded videos, or no room for one.
    private struct LimitReached: Error {}

    private func beginsAsOLE(_ content: URL) async throws -> Bool {
        try await runBlocking(stall: limits.copyStallSeconds, abandoned: abandoned) { _ in
            FileBytes(content)?.read(at: 0, count: Self.oleHeader.count) == Self.oleHeader
        }
    }

    /// The archive, the facts and their issues, all within `pptxSeconds`. A disk that hangs inside one read is left
    /// to the stall watchdog.
    private func read(_ content: URL) async throws -> Deck {
        try await runBlocking(stall: limits.copyStallSeconds, abandoned: abandoned) { [limits, fonts] probe in
            let end = ContinuousClock.now + .seconds(limits.pptxSeconds)
            let tick = {
                if probe.isCancelled { throw CancellationError() }
                if ContinuousClock.now >= end { throw TimeIsUp() }
                probe.progressed()
            }
            let reader = try ZipReader(content, limits: limits, tick: tick)
            let facts = try PPTXInspector.facts(in: reader, limits: limits, tick: tick)
            return Deck(reader: reader, facts: facts, issues: Self.issues(of: facts, fonts: fonts))
        }
    }

    /// A switch without `default` for each kind of error, so that a new case cannot be forgotten.
    static func issue(for error: any Error) -> PreflightIssue {
        switch error {
        case let error as ZipError:
            switch error {
            case .unreadable, .damaged, .wrongChecksum, .lessThanDeclared:
                return damaged
            case .entryTooLarge, .notWritable: // only from extracting a video: a limit, or a full disk
                return partlyChecked
            case .severalDisks, .tooManyEntries, .directoryTooLarge, .unpacksTooLarge, .outsideFile, .unsafeName,
                 .sameName, .link, .encrypted, .unsupportedMethod, .headerMismatch, .moreThanDeclared:
                return suspicious
            }
        case let error as XMLScanError:
            switch error {
            case .partTooLarge, .totalTooLarge, .tooManyElements:
                return partlyChecked
            case .documentType, .encoding, .malformed, .tooDeep, .tooManyAttributes, .tooManyNamespaces,
                 .attributeTooLarge:
                return suspicious
            }
        case let error as PPTXError:
            switch error {
            case .notPresentation, .missingPart:
                return damaged
            case .wrongPart, .repeatedSlide, .unsafeTarget, .tooManyRelationships:
                return suspicious
            }
        case is LimitReached:
            return partlyChecked
        case is TimeIsUp, is BlockingError:
            return .checkTimeout
        default:
            return suspicious
        }
    }

    // MARK: What the facts say

    private static func issues(of facts: PPTXFacts, fonts: FontCatalogue) -> [PreflightIssue] {
        var issues: [PreflightIssue] = []
        let hidden = hiddenNumbers(facts)
        func add(_ found: PreflightIssue, on slides: some Sequence<Int> = []) {
            var issue = found
            issue.slides = slides.sorted()
            issues.append(ofHidden(issue, hidden))
        }
        let slides = facts.outline.slides
        let numbered = slides.enumerated().map { (number: $0.offset + 1, slide: $0.element) }
        let isAllRead = facts.listedSlides <= slides.count

        if !isAllRead { add(partlyChecked) }
        if isAllRead, slides.allSatisfy(\.isHidden) { add(empty) }

        let placeheld = { (name: String) in placeholderFonts.contains(FontCatalogue.key(name)) }
        let embedded = Set(facts.embeddedFonts.map(FontCatalogue.key))
        let missing = facts.fonts.filter {
            !placeheld($0) && !embedded.contains(FontCatalogue.key($0)) && !fonts.has($0)
        }
        let own = facts.embeddedFonts.filter { !placeheld($0) && !fonts.has($0) }
        if !missing.isEmpty { add(fontMissing(missing)) }
        if !own.isEmpty { add(fontEmbedded(own)) }

        let links = facts.externalLinks
        let videoOrSound = [PPTXLinkKind.video, .audio, .media].compactMap { links[$0] }
        let gone = videoOrSound + [links[.image]].compactMap(\.self)
        if !gone.isEmpty || !facts.brokenVideoSlides.isEmpty {
            var issue = mediaLinked
            // A kind with no slide is linked from somewhere else in the deck, which is not known to be hidden.
            if !facts.brokenVideoSlides.isSubset(of: hidden)
                || videoOrSound.contains(where: { $0.isEmpty || !$0.isSubset(of: hidden) }) {
                issue.severity = .red
            }
            add(issue, on: gone.reduce(into: facts.brokenVideoSlides) { $0.formUnion($1) })
        }
        if !facts.missingMediaSlides.isEmpty { add(mediaMissing, on: facts.missingMediaSlides) }
        if let other = links[.other] { add(linked, on: other) }
        if facts.hasMacros { add(macros) }

        let crowded = numbered.filter { $0.slide.videos.count > safeModeVideos }.map(\.number)
        if !crowded.isEmpty { add(manyVideos, on: crowded) }
        if !hidden.isEmpty {
            var note = hiddenSlides(hidden.count)
            note.slides = hidden.sorted()
            issues.append(note) // as it is: it says itself that the slides are hidden
        }
        return issues
    }

    private static func hiddenNumbers(_ facts: PPTXFacts) -> Set<Int> {
        Set(facts.outline.slides.enumerated().filter(\.element.isHidden).map { $0.offset + 1 })
    }

    /// What concerns hidden slides alone is no reason for red. It is still told, as a hidden slide can be jumped to.
    private static func ofHidden(_ found: PreflightIssue, _ hidden: Set<Int>) -> PreflightIssue {
        guard !found.slides.isEmpty, hidden.isSuperset(of: found.slides) else { return found }
        var issue = found
        if issue.severity == .red { issue.severity = .amber }
        issue.text += found.slides.count == 1 ? " The slide is hidden." : " The slides are hidden."
        return issue
    }

    // MARK: Videos and sounds

    /// Each embedded part once. Only the parts that a slide shows as a video go through the video checks, as a sound
    /// would come back from them as unplayable; a sound is judged by its extension.
    private func mediaIssues(_ deck: Deck, _ job: ProcessingJob) async throws
        -> (issues: [PreflightIssue], isTimedOut: Bool) {
        var shown: [String: Set<Int>] = [:] // the videos of the outline, by part, with their slides
        var order: [String] = [] // the same parts, the one on the earliest slide first
        for (index, slide) in deck.facts.outline.slides.enumerated() {
            for part in slide.videos.compactMap(\.part) {
                if shown[part] == nil { order.append(part) }
                shown[part, default: []].insert(index + 1)
            }
        }
        var slides = shown
        for media in deck.facts.media { slides[media.part, default: []].formUnion(media.slides) }

        var windows: Set<String> = [] // parts that no Mac plays
        for part in slides.keys where Self.windowsExtensions.contains(Self.fileExtension(part)) { windows.insert(part) }
        let videos = order.filter { !windows.contains($0) }

        var issues: [PreflightIssue] = []
        func add(_ issue: PreflightIssue) { if !issues.contains(issue) { issues.append(issue) } }
        var found: [PreflightIssue] = [] // of the video checks, each kind once, in the order found
        var foundOn: [String: Set<Int>] = [:] // their slides, by text
        var uncheckedOn: Set<Int> = [] // with a video of a format that is not looked at
        let hidden = Self.hiddenNumbers(deck.facts)
        var isTimedOut = false
        var checked = 0
        let end = ContinuousClock.now + .seconds(limits.pptxVideoSeconds)
        /// The loop ends at the video at `index`: the ones after it are told of, with their slides.
        func leaveTheRest(after index: Int) {
            let left = videos.dropFirst(index + 1)
            guard !left.isEmpty else { return }
            var issue = Self.videosLeft
            issue.slides = left.reduce(into: Set<Int>()) { $0.formUnion(shown[$1] ?? []) }.sorted()
            add(Self.ofHidden(issue, hidden))
        }

        for (index, part) in videos.enumerated() {
            guard let fileExtension = Self.videoExtensions.first(where: { $0 == Self.fileExtension(part) }) else {
                uncheckedOn.formUnion(shown[part] ?? [])
                continue
            }
            guard let entry = deck.reader.entry(named: part) else {
                add(Self.partlyChecked)
                continue
            }
            guard checked < limits.pptxVideos, ContinuousClock.now < end else {
                add(Self.partlyChecked)
                break
            }
            checked += 1
            let name = "pptx-video-\(index + 1).\(fileExtension)"
            let file = job.work.appendingPathComponent(name, isDirectory: false)
            defer { try? FileManager.default.removeItem(at: file) }

            let isWindows: Bool
            do {
                isWindows = try await extract(entry, of: deck.reader, to: name, in: job.work, until: end)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                add(Self.issue(for: error))
                // A write that stalled has left its thread behind: no other video is tried.
                if error is BlockingError {
                    leaveTheRest(after: index)
                    break
                }
                continue
            }
            if isWindows {
                windows.insert(part)
                continue
            }

            // The check of one video has a deadline of its own, cut to what is left for all of them.
            var videoLimits = limits
            videoLimits.openSeconds = min(limits.openSeconds, (end - .now) / .seconds(1))
            let results = await videoCheck(file, videoLimits, abandoned)
            // A cancelled check finds nothing, which is not the same as a good video.
            if Task.isCancelled { throw CancellationError() }
            let isLate = results.contains(.checkTimeout)
            if isLate {
                if videoLimits.openSeconds < limits.openSeconds {
                    add(Self.partlyChecked)
                    break
                }
                isTimedOut = true
            }
            for result in results {
                if foundOn[result.text] == nil { found.append(result) }
                foundOn[result.text, default: []].formUnion(shown[part] ?? [])
            }
            job.progress(0.5 + 0.5 * Double(index + 1) / Double(videos.count))
            // Its thread is still at work. Each further video of this kind would leave one more behind, and after
            // `abandonedThreads` of them the library checks nothing until a restart.
            if isLate {
                leaveTheRest(after: index)
                break
            }
        }

        for result in found { add(Self.video(result, on: foundOn[result.text] ?? [], hidden: hidden)) }
        if !uncheckedOn.isEmpty { add(Self.videoUnchecked(on: uncheckedOn, hidden: hidden)) }
        if !windows.isEmpty {
            var issue = Self.videoFormat
            issue.slides = windows.reduce(into: Set<Int>()) { $0.formUnion(slides[$1] ?? []) }.sorted()
            // Also used from somewhere that is not a slide: not known to be hidden.
            let isElsewhere = windows.contains { slides[$0]?.isEmpty != false }
            add(isElsewhere ? issue : Self.ofHidden(issue, hidden))
        }
        return (issues, isTimedOut)
    }

    private static func fileExtension(_ part: String) -> String { (part as NSString).pathExtension.lowercased() }

    /// Writes the video to `name`, a name of ours, and says whether it is a Windows media file whatever it is called.
    /// After a failure or a cancel there is no file, also when the writing ends after the caller has gone on.
    private func extract(_ entry: ZipReader.Entry, of reader: ZipReader, to name: String, in work: URL,
                         until end: ContinuousClock.Instant) async throws -> Bool {
        try await runBlocking(stall: limits.copyStallSeconds, abandoned: abandoned) { [limits, freeSpace] probe in
            guard let free = try? freeSpace(work), free - Int64(clamping: entry.size) >= limits.freeBytes else {
                throw LimitReached()
            }
            let file = try reader.extract(entry, to: name, in: work, limit: limits.embeddedVideoBytes) {
                if probe.isCancelled { throw CancellationError() }
                if ContinuousClock.now >= end { throw LimitReached() }
                probe.progressed()
            }
            // The caller removes what is there when it goes on; this is for a file that was finished after that.
            if probe.isCancelled {
                try? FileManager.default.removeItem(at: file)
                throw CancellationError()
            }
            return FileBytes(file)?.read(at: 0, count: Self.asfHeader.count) == Self.asfHeader
        }
    }
}

// MARK: - The catalogue

extension PPTXCheck {
    static let damaged = issue(
        "file.damaged", .red,
        "The deck is damaged or was saved in an unusual way. Open it in PowerPoint and save it again.")
    static let lockedOrOld = issue(
        "pptx.locked-or-old", .red,
        "The deck has a password or is an old file with a new name. Ask for an unlocked .pptx.")
    static let oldFormat = issue("pptx.old-format", .amber, "Old .ppt files cannot be checked. Save it as .pptx.")
    static let suspicious = issue(
        "pptx.suspicious", .red,
        "The deck is built in an unusual way and was not checked. Open it in PowerPoint and save it again.")
    static let partlyChecked = issue(
        "pptx.partly-checked", .amber, "The deck is too large to be checked fully. Test it before the show.")
    static let videosLeft = issue(
        "pptx.partly-checked", .amber,
        "A video in this deck could not be checked in time, so the videos after it were not checked.")
    static let empty = issue("pptx.empty", .red, "The deck has no visible slides.")
    /// Red when a video or a sound is among them.
    static let mediaLinked = issue(
        "pptx.media-linked", .amber,
        "Some media are not in the file and will not play. Ask for the deck with media included.")
    static let mediaMissing = issue(
        "pptx.media-linked", .amber,
        "Some sounds or pictures are missing from the file. Ask for the deck with media included.")
    static let linked = issue(
        "pptx.links", .amber, "The deck is linked to other files and PowerPoint may ask to update them.")
    static let macros = issue("pptx.macros", .amber, "The deck contains macros and PowerPoint may ask about them.")
    static let videoFormat = issue(
        "pptx.video-format", .red,
        "A video or sound in the deck does not play on a Mac. Ask for MP4 (H.264, AAC).")
    static let manyVideos = issue(
        "pptx.many-videos", .amber, "In safe mode only \(safeModeVideos) videos on a slide are played.")

    static func fontMissing(_ names: Set<String>) -> PreflightIssue {
        issue("pptx.font-missing", .amber, "These fonts are missing and text may shift: \(listed(names))")
    }

    static func fontEmbedded(_ names: Set<String>) -> PreflightIssue {
        issue("pptx.font-embedded", .note, "These fonts come from the deck itself: \(listed(names))")
    }

    static func hiddenSlides(_ count: Int) -> PreflightIssue {
        issue("pptx.hidden", .note, count == 1 ? "1 hidden slide is skipped." : "\(count) hidden slides are skipped.")
    }

    private static let videoUncheckedID = "pptx.video-unchecked"

    /// A video whose extension is not among `videoExtensions`.
    static func videoUnchecked(on slides: Set<Int>, hidden: Set<Int> = []) -> PreflightIssue {
        let found = issue(videoUncheckedID, .amber,
                          "this video's format cannot be checked here and may not play; convert it to MP4.")
        return video(found, on: slides, hidden: hidden, id: videoUncheckedID)
    }

    /// What the video checks found, with the slides named in the text. Of hidden slides alone it is not red.
    static func video(_ found: PreflightIssue, on slides: Set<Int>, hidden: Set<Int> = [],
                      id: String = "pptx.video") -> PreflightIssue {
        let sorted = slides.sorted()
        let named = sorted.prefix(namedSlides).map(String.init).joined(separator: ", ")
        let more = sorted.count > namedSlides ? " and \(sorted.count - namedSlides) more" : ""
        let isHidden = !slides.isEmpty && slides.isSubset(of: hidden)
        let word = (isHidden ? "hidden " : "") + (sorted.count == 1 ? "slide" : "slides")
        let severity = isHidden && found.severity == .red ? .amber : found.severity
        return issue(id, severity, "On \(word) \(named)\(more): \(found.text)")
    }

    private static func issue(_ id: String, _ severity: IssueSeverity, _ text: String) -> PreflightIssue {
        PreflightIssue(id: id, severity: severity, text: text, slides: [])
    }

    /// Font names are a stranger's text: cleaned, each once, in order, and not more than a few.
    private static func listed(_ names: Set<String>) -> String {
        let cleaned = Set(names.map { LibraryTitle.cleaned($0) })
            .sorted { (FontCatalogue.key($0), $0) < (FontCatalogue.key($1), $1) }
        let more = cleaned.count > namedFonts ? " and \(cleaned.count - namedFonts) more" : ""
        return cleaned.prefix(namedFonts).joined(separator: ", ") + more + "."
    }
}
