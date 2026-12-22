import CoreGraphics
import Testing
@testable import PresenterLibrary

private let plain = PageCheck.Slide(pixels: CGSize(width: 1920, height: 1080))

private func issues(_ slides: [PageCheck.Slide], kind: ItemKindUnderTest = .pdf, notes: Bool = false,
                    total: Int? = nil) -> [PreflightIssue] {
    var check = PageCheck()
    for slide in slides { check.add(slide) }
    return check.issues(kind: kind == .pdf ? .pdf : .images, pdfNotes: notes ? .right : nil,
                        total: total ?? slides.count, limits: LibraryLimits())
}

private enum ItemKindUnderTest { case pdf, images }

private func summary(_ found: [PreflightIssue]) -> [String] {
    found.map { "\($0.id) \($0.severity) \($0.slides)" }
}

@Test func unreadableSlidesAreRedOnlyWhenNoneCanBeRead() {
    let gone = PageCheck.Slide(pixels: nil)
    #expect(summary(issues([plain, gone, plain])) == ["page.unreadable amber [2]"])
    #expect(summary(issues([gone, gone])) == ["page.unreadable red [1, 2]"])
    // Not all were looked at, so the others may well be read.
    #expect(summary(issues([gone, gone], total: 3)) == ["page.unreadable amber [1, 2]"])
    var damaged = plain
    damaged.fileIssues = [.fileDamaged] // drawn or not, the file of this slide is damaged
    #expect(summary(issues([plain, damaged], kind: .images)) == ["page.unreadable amber [2]"])
    var check = PageCheck()
    check.add(gone)
    check.add(damaged)
    #expect(!check.hasReadableSlide)
}

@Test func aSlideIsSlowOverTwoSeconds() {
    var limit = plain, over = plain
    limit.seconds = 2
    over.seconds = 2.01
    #expect(summary(issues([limit, over])) == ["page.slow amber [2]"])
    #expect(summary(issues([limit, over], kind: .images)) == ["page.slow amber [2]"])
}

@Test func widePagesNeedMoreThanHalfAndNoNotesSide() {
    // 2.3 : 1 as the player draws it, its height rounded up.
    let wide = PageCheck.Slide(pixels: CGSize(width: 3840, height: 1670))
    let justUnder = PageCheck.Slide(pixels: CGSize(width: 3840, height: 1672))
    #expect(summary(issues([wide, wide, plain])) == ["pdf.wide amber []"])
    #expect(issues([wide, wide, plain, plain]).isEmpty)
    #expect(issues([justUnder, justUnder, justUnder]).isEmpty)
    #expect(issues([wide, wide], notes: true).isEmpty)
    #expect(issues([wide, wide], kind: .images).isEmpty)
}

@Test func blankNeedsEveryPageWhite() {
    var white = plain
    white.isWhite = true
    #expect(summary(issues([white, white])) == ["pdf.blank amber []"])
    #expect(issues([white, plain]).isEmpty)
    #expect(issues([white, white], total: 3).isEmpty)
    #expect(issues([white, white], kind: .images).isEmpty)
    #expect(issues([], total: 0).isEmpty)
}

@Test func commentsAreANoteWithTheirPages() {
    var commented = plain
    commented.hasComment = true
    #expect(summary(issues([plain, commented])) == ["pdf.comments note [2]"])
    #expect(issues([commented], notes: true).isEmpty)
}

@Test func imageIssuesAreGatheredOverTheSlides() {
    var cut = plain, big = plain
    cut.fileIssues = [.imageTruncated, .imageAnimated]
    big.fileIssues = [.imageHuge, .imageTruncated]
    #expect(summary(issues([cut, plain, big], kind: .images))
        == ["image.truncated amber [1, 3]", "image.huge amber [3]", "image.animated amber [1]"])
}

@Test func theTextsAreThoseOfTheCatalogue() {
    let all = [PageCheck.filePassword, PageCheck.assetsMissing, PageCheck.pageSlow, PageCheck.pageUnreadable,
               PageCheck.pdfWide, PageCheck.pdfBlank, PageCheck.pdfComments]
    #expect(all.map { "\($0.id)|\($0.severity)|\($0.text)" } == [
        "file.password|red|The file needs a password. Ask the speaker for an unlocked copy.",
        "assets.missing|amber|There is no safe-mode copy, so nothing takes over if this item fails.",
        "page.slow|amber|Some slides take over 2 seconds to draw.",
        "page.unreadable|amber|Some slides cannot be read and will be black.",
        "pdf.wide|amber|The pages are very wide and may show speaker notes. Choose where the notes are.",
        "pdf.blank|amber|Every page is white. The file may be damaged.",
        "pdf.comments|note|Comments in the PDF are shown only as speaker notes.",
    ])
}
