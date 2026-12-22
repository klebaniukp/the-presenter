import Testing
@testable import PresenterCore

/// The operator reads these, so they are pinned: none names a file or a deck.
@Test(arguments: [
    (.fileMissing, "file missing"),
    (.unreadable, "file cannot be read"),
    (.passwordProtected, "file needs a password"),
    (.empty, "nothing to show in the file"),
    (.unsupported, "format not supported"),
    (.tooSlow, "slide not ready in time"),
    (.stopped, "stopped"),
    (.other("engine did not answer"), "engine did not answer"),
] as [(PlayerError, String)])
func playerErrorReason(error: PlayerError, reason: String) {
    #expect(error.reason == reason)
    #expect(!error.reason.isEmpty)
    #expect(!error.reason.contains("/"))
}

/// What a player is made from, field by field. A field missing here would leave a stale player waiting.
@Test(arguments: [
    ("title", .C, .C.changed { $0.title = "renamed" }, true, true),
    ("source", .C, .C.changed { $0.source = SourceFile(originalPath: "/other", checksum: "new") }, true, true),
    ("preflight", .C, .C.changed { $0.preflight = PreflightResult(status: .red, issues: ["font"]) }, true, true),
    ("end policy", .C, .C.changed { $0.endPolicy = .black }, true, true),
    ("safe-mode slide count", .C, .C.changed { $0.safeMode?.slideCount = 3 }, true, true),
    ("library path", .C, .C.moved, false, true),
    ("kind", .C, .C.of(.images), false, true),
    ("notes of a PDF", .C, .C.noted, false, true),
    ("side of the notes", .C.noted, .C.changed { $0.pdfNotes = .left }, false, true),
    ("notes of another kind", .A, .A.noted, true, true),
    ("safe-mode directory", .C, .C.newSafe, true, false),
    ("safe mode gone", .C, .C.changed { $0.safeMode = nil }, true, false),
] as [(String, Item, Item, Bool, Bool)])
func playerInputsCompared(name: String, old: Item, new: Item, samePrimary: Bool, sameSafeMode: Bool) {
    #expect((old.playerInputs(for: .primary) == new.playerInputs(for: .primary)) == samePrimary, "\(name)")
    #expect((old.playerInputs(for: .safeMode) == new.playerInputs(for: .safeMode)) == sameSafeMode, "\(name)")
}

@Test func playerInputsValues() {
    #expect(Item.C.noted.playerInputs(for: .primary) == PlayerInputs(path: "items/C", kind: .pdf, pdfNotes: .right))
    #expect(Item.A.noted.playerInputs(for: .primary) == PlayerInputs(path: "items/A", kind: .powerpoint))
    #expect(Item.C.noted.playerInputs(for: .safeMode) == PlayerInputs(path: "items/C/safe"))
    #expect(Item.C.changed { $0.safeMode = nil }.playerInputs(for: .safeMode) == nil)
}
