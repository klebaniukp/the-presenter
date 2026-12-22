# M7 U1: manifest public (2026-12-22)

## Changed (not committed)
- `Packages/PresenterPlayers/Sources/PresenterPlayers/SafeModeManifest.swift`: `SafeModeManifest`, `Overlay`, `Slide` are `public` and `Codable`; members, `read`, `file`, `fileName`, `version` are public; public initialisers (`version` defaults to 1, optional members to nil). Header comment updated: M7 owns the format. Reading rules and keys unchanged.
- `Packages/PresenterPlayers/Tests/PresenterPlayersTests/SafeModeTests.swift`: three tests added (fixed version 1 JSON decodes and is written back as the same text with sorted keys; encode then decode; an encoded manifest is read by `read` and played by the safe-mode source). Existing tests unchanged.

## Checks
- `swift build --package-path Packages/PresenterPlayers`: `Build complete!`; a build from an empty scratch path also completed with 0 `warning:` lines.
- `swift test --package-path Packages/PresenterPlayers`: exit 0, `Test run with 114 tests in 8 suites passed after 20.958 seconds.` (111 before).
- `scripts/test.sh`: exit 0, `All 6 packages passed`.
- Mutation: an encoder writing `note` instead of `notes` for a slide: `versionOneJSONIsReadAndWrittenAsItWas` failed, as did the other two new tests. Source restored, byte-identical (`cmp`).

## Differences from the spec
- The fixed-JSON test also compares the encoder's output with the fixed text, because a decode-only test would not catch an encoder-only key change.

## Not verified
- Use of the public API from another module without `@testable` (first real user is U8).
