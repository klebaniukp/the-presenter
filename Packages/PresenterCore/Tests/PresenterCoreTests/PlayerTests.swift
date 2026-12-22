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
