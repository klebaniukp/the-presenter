# U8 report: player factory, switch-time test, end-to-end show run

Status: done, not committed. 2026-12-22.

## What changed (paths under `Packages/PresenterPlayers` unless shown)

- `Sources/PresenterPlayers/OwnPlayerFactory.swift` (new): `libraryRoot`, `outputPixelSize`, the mapping and the path check.
- `Sources/PresenterPlayers/VideoPlayer.swift`: only the comment on `player` (was "For tests").
- `Tests/PresenterPlayersTests/OwnPlayerFactoryTests.swift` (new, 7 test functions; also holds the `TestLibrary` fixture).
- `Tests/PresenterPlayersTests/ShowRunTests.swift` (new, 2 tests; `RecordingOutput` and `ShowRig`).
- `Tests/PresenterPlayersTests/SwitchTimeTests.swift` (new, 1 test).
- `docs/WORK_PLAN.md`: M4's five checkboxes ticked; a note that "on the output display" stays open until M2.

## Factory behaviour

| Item | `.primary` | `.safeMode` |
|---|---|---|
| pdf (with `pdfNotes`) | `PagedPlayer.pdf` | `PagedPlayer.safeMode` |
| images | `PagedPlayer.images` | `PagedPlayer.safeMode` |
| video | `VideoPlayer` | `PagedPlayer.safeMode` |
| powerpoint, keynote, html | nil | `PagedPlayer.safeMode` |

Safe mode without `safeMode` assets: nil. The same path rule holds for `libraryPath` and the safe-mode folder: nil, and one log line without the path, for an absolute path (also one pointing inside), any `..` component (also one that stays inside), a link that leads out, a dangling link, or a path that resolves to the library root itself. A missing file inside the library gets a player, which fails with "file missing".

The check resolves one component at a time. Probe result on macOS 26: `resolvingSymlinksInPath` on the whole path leaves `linked/not-there.pdf` and a dangling link unresolved, so both looked inside and would have been followed if the target appeared later.

## What the operator sees for PowerPoint and Keynote until M5 and M6

Shown by `decksThatCannotPlayFallToSafeModeOrTheLoop`:

1. When the deck is up next: notice `preloadFailed`, "format not supported".
2. When its turn comes: notice `playbackFailed(primary)`, "format not supported".
3. With a safe-mode copy: that copy plays. Without one: the situational item if armed, else the loop (only the loop case is run here).

So every such deck raises two notices. The safe-mode copy is never prepared in advance (the coordinator preloads `.primary` only), so it opens when its turn comes, behind the curtain.

## Switch time

31-page PDF at 3840 x 2160, 30 Next and 30 Previous, debug build, this Mac (14 cores). Final files, three full-suite runs:

| Run | Call, median | Call, maximum | Preparation per slide, median / maximum | Open and first slides |
|---|---|---|---|---|
| 1 | 0.32 ms | 0.39 ms | 5.78 / 43.84 ms | 148.85 ms |
| 2 | 0.31 ms | 0.48 ms | 5.74 / 47.01 ms | 136.32 ms |
| 3 | 0.31 ms | 0.46 ms | 5.75 / 50.57 ms | 155.65 ms |

With 12 busy-loop processes added, six runs: call median 0.31 to 0.35 ms, maximum 0.70 to 1.92 ms. "Preparation" is the time from the return of a press until the renderer is idle again (polled every 1 ms), 57 samples.

## Checks run

| Check | Result |
|---|---|
| `swift build --package-path Packages/PresenterPlayers` | `Build complete!` |
| Clean build with tests into a separate folder | exit 0, 0 lines with `warning:` |
| `swift test --package-path Packages/PresenterPlayers`, three in a row, final files | exit 0 each: `Test run with 100 tests in 8 suites passed` after 9.160, 9.169, 9.078 seconds (90 tests before) |
| Same, six times under load | exit 0 each, 9.5 to 10.0 s |
| `swift test --package-path Packages/PresenterCore` | exit 0, `Test run with 112 tests in 0 suites passed` |
| `scripts/test.sh` | exit 0, `All 6 packages passed` |
| `grep -rn "try!\|fatalError\|as!" Packages/PresenterPlayers/Sources` | empty |
| Temporary folders after a normal run; leftover processes | none; none |
| Home paths or names in sources, tests, work plan | none |

Mutations, each failing a test, each source restored byte-identical (SHA-256 compared):

| Mutation | Failing test |
|---|---|
| (i) `..` check removed | `aPathThatLeavesTheLibraryGivesNoPlayer` |
| (ii) symlink check removed | same |
| (ii-b) only the dangling-link check removed | same |
| (ii-c) whole path resolved at once | same |
| (ii-d) containment prefix without "/" | same |
| (iii) player for a PowerPoint primary | `kindAndModeGiveThePlayer`, `decksThatCannotPlayFallToSafeModeOrTheLoop` |
| (iv) `pdfNotes` not passed on | `pdfNotesReachThePlayer` |
| (t1) 60 ms sleep before showing a page (`PagedPlayer`, temporary) | `aPreparedSlideAt4KIsSwitchedInUnder50Milliseconds` (median 70 ms) |
| (t2) `positionChanged` sent after the call (`PagedPlayer`, temporary) | same, at the "event arrived inside the call" lines |

The mutations ran before a last test-only change (one player muted, more robust waits in `ShowRunTests`); the three final runs are after it.

The t2 run crashed the test runner (see below), so 14 temporary test folders stayed behind; I removed them by name. Three `probe-*` folders in the temp directory date from about 06:40, before this unit; I left them.

## Defects in earlier units or the core

The end-to-end run exposed none: the controller, coordinator and players behaved as the spec says. Two weaknesses in earlier **tests**, both seen only under a mutation, not changed:

- `VideoPlayerTests.swift:130` (`previousAndGoToReplayFromTheStart`) needs the main actor free within a frame or two. It failed when the mutation blocked the main thread 60 ms per slide. Not seen in the normal or loaded runs.
- `PagedPlayerTests.swift`, `Stage.start` captures `[unowned self]`: a late event ends the whole test process ("Attempted to read an unowned reference") instead of failing one test.

## Differences from the spec

- A path that leaves the library: the spec's table says `failed`, "file missing". The factory gives nil, as the brief and the U8 paragraph's "gives no player" require, so the operator reads "format not supported". A truer reason needs a change to `PlayerFactory` or the coordinator in the core.
- `PlayerFactory.makePlayer` is documented in the core as "touches no file". The factory opens none, but the link check reads file system metadata on the main thread. The comment in `PlayerCoordinator.swift` should say so; not changed.
- The loop flag is not a factory input (`makePlayer(for:mode:)`); the coordinator passes it to `start`. Tested through the real controller and coordinator (`theLoopFlagReachesThePlayer`, and the loop video in the show run).
- The path rule repeats part of `SafeModeManifest.file`, which accepts regular files only and so cannot check deck folders.

## For M2

- A preloaded player keeps the `outputPixelSize` it was made with. The output must call `setOutputPixelSize` in `attach`, not only on display change.
- `makePlayer` returns `any Player` (the protocol's type); the output casts to `StagePlayer` for the view.

## Not verified

- Anything on a display: the 50 ms ends where the picture is on the view's layer.
- Release build timing; macOS 14 and 15; sound (every player is muted).
- The refusal log line itself (a fixed string; no test reads the log).
- The path check on a slow or network volume, and on a library on a case-sensitive volume.
- A file swapped for a link after the factory's check and before the player opens it (not covered by design).

## Fix round (review)

2026-12-22, branch `feat/m4-9-review-core`, not committed. Findings K2, K3, K4 (`review-core.md` 2 to 4). Where this differs from the sections above, this section holds.

### Changes

- **K2.** `PlayerFactory.makePlayer` is now `throws(PlayerError) -> any Player` (no optional). `PlayerCoordinator` passes `error.reason` on, for a start and for a preload. `OwnPlayerFactory` throws `.unsupported` for PowerPoint, Keynote and HTML primaries, and `.fileMissing` for a refused path and for safe mode without assets. A missing file inside the library still gets a player, which reports "file missing" itself. The reducer is unchanged; `PresenterCore` imports only Foundation; the reasons are fixed strings without a path.
- A PowerPoint item whose path also leaves the library reads "format not supported": the kind is decided before the path.
- **K3.** `RecordingOutput` mutes the player on stage again on `setCover`, which the coordinator forwards just after it has written `isMuted`. `ShowRunTests` asserts that the first loop player is muted after uncovering, and every attached player at the end of both runs. One sentence in the spec's hosting section says that a mute set in `attach` does not last.
- **K4.** The comments on `PlayerFactory.makePlayer` and on `OwnPlayerFactory.makePlayer` now say that no file is opened or read, that path metadata is read, and that this can wait on a slow or sleeping volume. Comment only, so no test.

Tests: `noPlayerForAStartOrAPreload` runs with `.unsupported` and `.fileMissing`; new `theOperatorReadsWhyAnItemCannotPlay` (real controller, coordinator and factory: a linked-out PDF, a `..` video, a missing PDF and video read "file missing", a PowerPoint deck reads "format not supported").

### Each fix reverted (source restored byte-identical each time)

| Revert | Failing tests |
|---|---|
| K2: coordinator sends `.unsupported` again | core: `noPlayerForAStartOrAPreload`; players: `theOperatorReadsWhyAnItemCannotPlay` (the two path-escape rows) |
| K2: factory refuses with `.unsupported` | `aPathThatLeavesTheLibraryGivesNoPlayer`, `theOperatorReadsWhyAnItemCannotPlay` |
| K3: the `setCover` mute removed | `loopToPDFToImagesToVideoAndBackToTheLoop`, `decksThatCannotPlayFallToSafeModeOrTheLoop` |

K2 cannot be reverted in full with the new tests in place (they do not compile against the optional signature), so its behaviour was reverted.

### Checks

| Check | Result |
|---|---|
| Baseline before the changes | core 112 passed, players 100 passed |
| Clean build with tests, both packages | exit 0, 0 lines with `warning:` |
| `swift test --package-path Packages/PresenterCore`, three times | exit 0 each, `Test run with 112 tests in 0 suites passed` |
| `swift test --package-path Packages/PresenterPlayers`, three times | exit 0 each, `Test run with 101 tests in 8 suites passed` |
| Coverage of `PlayerCoordinator.swift` | regions 65/65, functions 14/14, lines 116/116 |
| `grep -rn "try!\|fatalError\|as!"` in both packages' `Sources` | empty |

- U2's report does not record its coverage command. Used: `swift test --enable-code-coverage`, then `xcrun llvm-cov report` on the file. U2 counted 15 functions; the difference is, by reasoning, the removed `??` autoclosure.
- At the end a test run of another worktree (`m1`) was going on; its process and temporary folder were left alone.
- `scripts/test.sh` not run, as instructed.

### Left as it is

The spec's code block under "Changes in `PresenterCore`" still shows the optional `makePlayer`, "touches no file" and the fixed `.unsupported` reason, and the note "Known until M5 and M6" still says the factory returns nil. Only the one hosting sentence was in scope.
